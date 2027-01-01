import 'package:material_ui/material_ui.dart';
import 'package:tongcut_assets/tongcut_assets.dart' as assets;

import '../design/tokens.dart';
import '../home/library_packs.dart' show loadLibraryTemplates;
import '../home/user_template.dart';
import '../l10n/app_locale.dart';

/// Templates screen (L2 + asset-pack expansion): the own pack.
///
/// Lists the bundled + installed-pack templates (worldwide
/// categories plus the K4 starters) parsed through the pack model
/// ([assets.TemplateDef]), searchable + filterable by own category
/// through the catalogue index ([assets.LibraryIndex]: name/
/// category/tags/canvas tokens, facet counts) over a virtualised
/// sliver grid, so the screen scales toward the owner-later
/// 10,000+ template catalogue without building every card. "Use
/// template" hands the definition to
/// [onUseTemplate], which instantiates + saves a draft project and
/// opens it in the editor. No sample media is bundled — slots are
/// user-filled placeholders, and the screen says so.
class TemplatesScreen extends StatefulWidget {
  const TemplatesScreen({
    super.key,
    required this.onUseTemplate,
    this.loader = loadLibraryTemplates,
    this.userTemplates = const [],
    this.onUseUserTemplate,
    this.onExportUserTemplate,
    this.onShareUserTemplate,
    this.onDeleteUserTemplate,
    this.onImportUserTemplate,
  });

  /// Called with the chosen template definition.
  final void Function(assets.TemplateDef template) onUseTemplate;

  /// Injectable for tests; defaults to bundled + installed packs.
  final Future<List<assets.TemplateDef>> Function() loader;

  /// The user's own saved templates (save-own-template slice).
  final List<UserTemplate> userTemplates;
  final void Function(UserTemplate template)? onUseUserTemplate;

  /// Exports a shareable template file; returns a status message.
  final Future<String> Function(UserTemplate template)? onExportUserTemplate;

  /// Exports the template file and shares it through the platform
  /// share sheet (honest folder fallback on Windows/Linux);
  /// returns a status message stating what happened.
  final Future<String> Function(UserTemplate template)? onShareUserTemplate;
  final void Function(UserTemplate template)? onDeleteUserTemplate;

  /// Imports a shared template file by path; returns a status
  /// message and the refreshed own-template list.
  final Future<(String, List<UserTemplate>)> Function(String path)?
  onImportUserTemplate;

  @override
  State<TemplatesScreen> createState() => _TemplatesScreenState();
}

class _TemplatesScreenState extends State<TemplatesScreen> {
  late Future<List<assets.TemplateDef>> _future;
  String _category = 'all';
  String _query = '';
  final _searchController = TextEditingController();
  String? _userNotice;
  late List<UserTemplate> _userTemplates = widget.userTemplates;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _importUserTemplate() async {
    final controller = TextEditingController();
    final path = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.t('Import template file')),
        content: TextField(
          key: const Key('user-template-import-field'),
          controller: controller,
          autofocus: true,
          decoration: InputDecoration(
            labelText: context.t('Path to .tongcut-template.json file'),
          ),
          onSubmitted: (v) => Navigator.of(context).pop(v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.t('Cancel')),
          ),
          FilledButton(
            key: const Key('user-template-import-confirm'),
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: Text(context.t('Import')),
          ),
        ],
      ),
    );
    if (path == null || path.trim().isEmpty) return;
    final (message, refreshed) = await widget.onImportUserTemplate!(
      path.trim(),
    );
    if (mounted) {
      setState(() {
        _userNotice = message;
        _userTemplates = refreshed;
      });
    }
  }

  Widget _userTemplatesSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(context.t('Your templates'), style: TcType.headline),
            ),
            if (widget.onImportUserTemplate != null)
              FilledButton.icon(
                key: const Key('user-template-import'),
                onPressed: _importUserTemplate,
                icon: const Icon(Icons.file_open_outlined, size: 18),
                label: Text(context.t('Import file')),
              ),
          ],
        ),
        const SizedBox(height: TcSpacing.xs),
        Text(
          context.t(
            'Saved from your own projects. Media becomes placeholder slots; bundled own music keeps playing. Export writes a shareable .tongcut-template.json file (no media, no device paths inside).',
          ),
          style: TcType.bodySecondary,
        ),
        if (_userNotice != null) ...[
          const SizedBox(height: TcSpacing.sm),
          Text(
            _userNotice!,
            key: const Key('user-template-notice'),
            style: TcType.bodySecondary,
          ),
        ],
        const SizedBox(height: TcSpacing.md),
        if (_userTemplates.isEmpty)
          Card(
            key: Key('user-templates-empty'),
            child: Padding(
              padding: EdgeInsets.all(TcSpacing.lg),
              child: Text(
                context.t(
                  'No saved templates yet — save one from a draft (draft menu) or from inside the editor.',
                ),
                style: TcType.bodySecondary,
              ),
            ),
          )
        else
          for (final template in _userTemplates)
            Card(
              key: Key('user-template-${template.id}'),
              child: Padding(
                padding: const EdgeInsets.all(TcSpacing.md),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(
                          Icons.bookmark_outline,
                          color: TcColors.matteLemon,
                        ),
                        const SizedBox(width: TcSpacing.sm),
                        Expanded(
                          child: Text(
                            template.name,
                            style: TcType.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: TcSpacing.xs),
                    Text(
                      context.t(
                        '{0}×{1} · {2}s · {3} clips · {4} media slots',
                        [
                          template.snapshot.canvas.width,
                          template.snapshot.canvas.height,
                          template.duration.inMilliseconds / 1000,
                          template.clipCount,
                          template.placeholderCount,
                        ],
                      ),
                      style: TcType.caption,
                    ),
                    const SizedBox(height: TcSpacing.sm),
                    Wrap(
                      spacing: TcSpacing.xs,
                      children: [
                        FilledButton(
                          key: Key('use-user-template-${template.id}'),
                          onPressed: widget.onUseUserTemplate == null
                              ? null
                              : () => widget.onUseUserTemplate!(template),
                          child: Text(context.t('Use')),
                        ),
                        if (widget.onExportUserTemplate != null)
                          OutlinedButton.icon(
                            key: Key('export-user-template-${template.id}'),
                            icon: const Icon(
                              Icons.ios_share_outlined,
                              size: 18,
                            ),
                            label: Text(context.t('Export file')),
                            onPressed: () async {
                              final message =
                                  await widget.onExportUserTemplate!(template);
                              if (mounted) {
                                setState(() => _userNotice = message);
                              }
                            },
                          ),
                        if (widget.onShareUserTemplate != null)
                          FilledButton.icon(
                            key: Key('share-user-template-${template.id}'),
                            icon: const Icon(Icons.share_outlined, size: 18),
                            label: Text(context.t('Share')),
                            onPressed: () async {
                              final message = await widget.onShareUserTemplate!(
                                template,
                              );
                              if (mounted) {
                                setState(() => _userNotice = message);
                              }
                            },
                          ),
                        if (widget.onDeleteUserTemplate != null)
                          IconButton(
                            key: Key('delete-user-template-${template.id}'),
                            tooltip: context.t('Delete template'),
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () {
                              widget.onDeleteUserTemplate!(template);
                              setState(
                                () => _userTemplates = [
                                  for (final t in _userTemplates)
                                    if (t.id != template.id) t,
                                ],
                              );
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
        const SizedBox(height: TcSpacing.lg),
        const Divider(),
        const SizedBox(height: TcSpacing.lg),
      ],
    );
  }

  @override
  void initState() {
    super.initState();
    _future = widget.loader();
  }

  @override
  Widget build(BuildContext context) {
    final layout = TcBreakpoints.of(context);
    return Scaffold(
      key: const Key('templates-screen'),
      appBar: AppBar(
        title: Semantics(header: true, child: Text(context.t('Templates'))),
      ),
      body: FutureBuilder<List<assets.TemplateDef>>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          if (snapshot.hasError) {
            return _TemplatesError(
              error: '${snapshot.error}',
              onRetry: () => setState(() => _future = widget.loader()),
            );
          }
          final templates = snapshot.data ?? const [];
          if (templates.isEmpty && _userTemplates.isEmpty) {
            return Center(
              child: Text(
                context.t('No templates in the bundled starter pack.'),
                style: TcType.bodySecondary,
              ),
            );
          }
          // Catalogue index over bundled + installed templates:
          // search tokens from name/category/tags/canvas, category
          // facets with counts, paged results for the grid.
          final byId = {for (final t in templates) t.id: t};
          final index = assets.LibraryIndex([
            for (final t in templates)
              assets.LibraryEntry(
                id: t.id,
                kind: 'template',
                name: t.name,
                category: t.category,
                tags: t.tags,
                canvas: t.canvas,
              ),
          ]);
          final facets = index.facets(text: _query);
          final categories = <String>[
            'all',
            for (final c in index.categories)
              if ((facets.categories[c] ?? 0) > 0) c,
          ];
          final page = index.query(
            text: _query,
            categories: _category == 'all' ? null : {_category},
            limit: templates.isEmpty ? 1 : templates.length,
          );
          final shown = [for (final entry in page.entries) byId[entry.id]!];
          return CustomScrollView(
            key: const Key('templates-scroll'),
            slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(
                  layout.pagePadding,
                  layout.pagePadding,
                  layout.pagePadding,
                  0,
                ),
                sliver: SliverList.list(
                  children: [
                    if (_userTemplates.isNotEmpty ||
                        widget.onUseUserTemplate != null ||
                        widget.onImportUserTemplate != null)
                      _userTemplatesSection(),
                    Text(
                      context.t(
                        'Own asset pack — {0} templates generated in-house, no third-party templates. Slots are placeholders for your own media.',
                        [templates.length],
                      ),
                      key: const Key('templates-pack-note'),
                      style: TcType.bodySecondary,
                    ),
                    const SizedBox(height: TcSpacing.sm),
                    TextField(
                      key: const Key('templates-search'),
                      controller: _searchController,
                      decoration: InputDecoration(
                        labelText: context.t('Search templates'),
                        hintText: context.t(
                          'Name, category, tag or canvas (9:16)',
                        ),
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _query.isEmpty
                            ? null
                            : IconButton(
                                key: const Key('templates-search-clear'),
                                tooltip: context.t('Clear search'),
                                icon: const Icon(Icons.clear),
                                onPressed: () => setState(() {
                                  _query = '';
                                  _searchController.clear();
                                }),
                              ),
                      ),
                      onChanged: (value) =>
                          setState(() => _query = value.trim()),
                    ),
                    const SizedBox(height: TcSpacing.sm),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        context.t('{0} of {1} templates shown', [
                          page.total,
                          templates.length,
                        ]),
                        key: const Key('templates-result-count'),
                        style: TcType.caption,
                      ),
                    ),
                    const SizedBox(height: TcSpacing.sm),
                    Wrap(
                      spacing: TcSpacing.xs,
                      runSpacing: TcSpacing.xs,
                      children: [
                        for (final category in categories)
                          ChoiceChip(
                            key: Key('templates-category-$category'),
                            label: Text(
                              category == 'all'
                                  ? context.tKnown(category)
                                  : '${context.tKnown(category)} '
                                        '(${facets.categories[category]})',
                            ),
                            selected: _category == category,
                            onSelected: (_) =>
                                setState(() => _category = category),
                          ),
                      ],
                    ),
                    const SizedBox(height: TcSpacing.md),
                    if (shown.isEmpty)
                      Card(
                        key: const Key('templates-no-matches'),
                        child: Padding(
                          padding: const EdgeInsets.all(TcSpacing.lg),
                          child: Text(
                            context.t(
                              'No templates match your search. Try another name, category or canvas.',
                            ),
                            style: TcType.bodySecondary,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              if (shown.isNotEmpty)
                SliverPadding(
                  padding: EdgeInsets.fromLTRB(
                    layout.pagePadding,
                    0,
                    layout.pagePadding,
                    layout.pagePadding,
                  ),
                  sliver: SliverGrid.builder(
                    key: const Key('templates-grid'),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: layout.gridColumns,
                      crossAxisSpacing: TcSpacing.md,
                      mainAxisSpacing: TcSpacing.md,
                      childAspectRatio: 0.8,
                    ),
                    itemCount: shown.length,
                    itemBuilder: (context, i) => _TemplateCard(
                      template: shown[i],
                      onUse: () => widget.onUseTemplate(shown[i]),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _TemplateCard extends StatelessWidget {
  const _TemplateCard({required this.template, required this.onUse});

  final assets.TemplateDef template;
  final VoidCallback onUse;

  @override
  Widget build(BuildContext context) {
    return Card(
      key: Key('template-${template.id}'),
      child: Padding(
        padding: const EdgeInsets.all(TcSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Center(
                // Fixed preview height so portrait (9:16) boxes are
                // wide enough for their label at readable size.
                child: SizedBox(
                  height: 128,
                  child: AspectRatio(
                    aspectRatio: template.aspectRatio.clamp(0.4, 2.5),
                    child: Container(
                      decoration: BoxDecoration(
                        color: TcColors.carbon600,
                        borderRadius: BorderRadius.circular(TcRadius.md),
                        border: Border.all(color: TcColors.matteLemonDim),
                      ),
                      alignment: Alignment.center,
                      padding: const EdgeInsets.all(TcSpacing.xs),
                      // Canvas label (e.g. 9:16) must never wrap inside
                      // the narrow portrait box: single line, scaled
                      // down to fit instead of breaking as 9:1/6.
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          template.canvas,
                          style: TcType.label,
                          maxLines: 1,
                          softWrap: false,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: TcSpacing.sm),
            Text(
              context.tKnown(template.name),
              style: TcType.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              context.t('{0} · {1} slots · {2}s · filter {3}', [
                template.category,
                template.slots.length,
                template.totalDurationSeconds.toStringAsFixed(1),
                template.filterId,
              ]),
              style: TcType.caption,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
            if (template.textSlots.isNotEmpty)
              Text(
                context.t('Text: {0}', [template.textSlots.join(', ')]),
                style: TcType.caption,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            const SizedBox(height: TcSpacing.sm),
            // Full card width + single-line label: context.t('Use template')
            // must never wrap to two lines in the narrow card.
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                key: Key('use-template-${template.id}'),
                onPressed: onUse,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(
                    horizontal: TcSpacing.sm,
                    vertical: TcSpacing.sm,
                  ),
                ),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    context.t('Use template'),
                    maxLines: 1,
                    softWrap: false,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TemplatesError extends StatelessWidget {
  const _TemplatesError({required this.error, required this.onRetry});

  final String error;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(TcSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.error_outline, color: TcColors.matteLemon),
            const SizedBox(height: TcSpacing.sm),
            Text(
              context.t('Starter templates failed to load: {0}', [error]),
              style: TcType.bodySecondary,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: TcSpacing.md),
            FilledButton(onPressed: onRetry, child: Text(context.t('Retry'))),
          ],
        ),
      ),
    );
  }
}
