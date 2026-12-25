import 'package:material_ui/material_ui.dart';

import '../design/theme.dart';
import '../design/tokens.dart';
import 'editor_screen.dart';

/// Home shell (S4): new project, drafts placeholder, templates/photo entries.
/// Only navigation is real; unbuilt entries say so via [showComingIn].
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  void _newProject(BuildContext context) {
    Navigator.of(context)
        .push(MaterialPageRoute<void>(builder: (_) => const EditorScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final layout = TcBreakpoints.of(context);
    final content = _HomeContent(layout: layout, onNewProject: _newProject);

    return Scaffold(
      key: Key('home-${layout.name}'),
      appBar: AppBar(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.movie_creation, color: TcColors.matteLemon),
            SizedBox(width: TcSpacing.sm),
            Text('TongCut', style: TcType.headline),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Settings',
            onPressed: () => showComingIn(context, 'Settings', 'S17'),
          ),
        ],
      ),
      body: layout.isDesktop
          ? Row(
              children: [
                _SideNav(onNewProject: () => _newProject(context)),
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
                if (i == 1) showComingIn(context, 'Templates', 'S16');
                if (i == 2) showComingIn(context, 'Photo editor', 'S16');
              },
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.home_outlined),
                  selectedIcon: Icon(Icons.home),
                  label: 'Home',
                ),
                NavigationDestination(
                  icon: Icon(Icons.dashboard_customize_outlined),
                  label: 'Templates',
                ),
                NavigationDestination(
                  icon: Icon(Icons.photo_outlined),
                  label: 'Photo',
                ),
              ],
            )
          : null,
    );
  }
}

class _SideNav extends StatelessWidget {
  const _SideNav({required this.onNewProject});
  final VoidCallback onNewProject;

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
            label: const Text('New project'),
          ),
          const SizedBox(height: TcSpacing.lg),
          const ListTile(
            leading: Icon(Icons.home, color: TcColors.matteLemon),
            title: Text('Home'),
            selected: true,
          ),
          ListTile(
            leading: const Icon(Icons.dashboard_customize_outlined),
            title: const Text('Templates'),
            onTap: () => showComingIn(context, 'Templates', 'S16'),
          ),
          ListTile(
            leading: const Icon(Icons.photo_outlined),
            title: const Text('Photo editor'),
            onTap: () => showComingIn(context, 'Photo editor', 'S16'),
          ),
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: const Text('Projects'),
            onTap: () => showComingIn(context, 'Project storage', 'S5'),
          ),
        ],
      ),
    );
  }
}

class _HomeContent extends StatelessWidget {
  const _HomeContent({required this.layout, required this.onNewProject});
  final TcLayout layout;
  final void Function(BuildContext) onNewProject;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: EdgeInsets.all(layout.pagePadding),
      children: [
        const Text('Offline premium video editor', style: TcType.display),
        const SizedBox(height: TcSpacing.xs),
        const Text(
          'Android · iOS · Windows · macOS · Linux — no watermark, '
          'no account needed.',
          style: TcType.bodySecondary,
        ),
        const SizedBox(height: TcSpacing.lg),
        // Entry cards: new project is real navigation; the rest are honest
        // placeholders naming their slice.
        Wrap(
          spacing: TcSpacing.md,
          runSpacing: TcSpacing.md,
          children: [
            _EntryCard(
              key: const Key('entry-new-project'),
              icon: Icons.add_circle_outline,
              title: 'New project',
              subtitle: 'Start in the editor shell',
              accent: true,
              onTap: () => onNewProject(context),
            ),
            _EntryCard(
              key: const Key('entry-templates'),
              icon: Icons.dashboard_customize_outlined,
              title: 'Templates',
              subtitle: 'Own template library',
              onTap: () => showComingIn(context, 'Templates', 'S16'),
            ),
            _EntryCard(
              key: const Key('entry-photo'),
              icon: Icons.photo_outlined,
              title: 'Photo editor',
              subtitle: 'Crop, filters, collage',
              onTap: () => showComingIn(context, 'Photo editor', 'S16'),
            ),
          ],
        ),
        const SizedBox(height: TcSpacing.xl),
        const Row(
          children: [
            Text('Drafts', style: TcType.headline),
            SizedBox(width: TcSpacing.sm),
            Chip(label: Text('placeholder')),
          ],
        ),
        const SizedBox(height: TcSpacing.xs),
        const Text(
          'Project storage and autosave arrive in S5; these tiles are '
          'placeholders, not saved projects.',
          style: TcType.bodySecondary,
        ),
        const SizedBox(height: TcSpacing.md),
        GridView.builder(
          key: const Key('drafts-placeholder-grid'),
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: layout.gridColumns,
            crossAxisSpacing: TcSpacing.md,
            mainAxisSpacing: TcSpacing.md,
            childAspectRatio: 0.85,
          ),
          itemCount: 4,
          itemBuilder: (context, i) => _DraftPlaceholder(index: i),
        ),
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
      width: 200,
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

class _DraftPlaceholder extends StatelessWidget {
  const _DraftPlaceholder({required this.index});
  final int index;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: InkWell(
        borderRadius: BorderRadius.circular(TcRadius.lg),
        onTap: () => showComingIn(context, 'Opening drafts', 'S5'),
        child: Padding(
          padding: const EdgeInsets.all(TcSpacing.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Expanded(
                child: Center(
                  child: Icon(
                    Icons.movie_outlined,
                    size: 40,
                    color: TcColors.textMuted,
                  ),
                ),
              ),
              Text('Placeholder draft ${index + 1}', style: TcType.title),
              const Text('Not a saved project yet', style: TcType.caption),
            ],
          ),
        ),
      ),
    );
  }
}
