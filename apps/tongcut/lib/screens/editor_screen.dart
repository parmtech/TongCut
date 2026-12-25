import 'package:material_ui/material_ui.dart';

import 'package:tongcut_render/tongcut_render.dart';

import '../design/theme.dart';
import '../design/tokens.dart';
import '../preview/gpu_preview.dart';
import '../timeline/timeline_widget.dart';

/// One editor tool entry. [slice] is where it gets built (blueprint §10);
/// until then tapping it shows an honest "coming in Sx" notice.
class _Tool {
  const _Tool(this.icon, this.label, this.slice);
  final IconData icon;
  final String label;
  final String slice;
}

const _tools = <_Tool>[
  _Tool(Icons.content_cut, 'Edit', 'S6'),
  _Tool(Icons.audiotrack_outlined, 'Audio', 'S10'),
  _Tool(Icons.text_fields, 'Text', 'S9'),
  _Tool(Icons.emoji_emotions_outlined, 'Stickers', 'S9'),
  _Tool(Icons.auto_awesome_outlined, 'Effects', 'S7'),
  _Tool(Icons.filter_outlined, 'Filters', 'S12'),
  _Tool(Icons.closed_caption_outlined, 'Captions', 'S9'),
  _Tool(Icons.face_retouching_natural_outlined, 'Beauty', 'S15'),
  _Tool(Icons.aspect_ratio, 'Canvas', 'S6'),
];

void _toolTap(BuildContext context, _Tool tool) {
  if (tool.label == 'Edit') {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Timeline below — split, trim, reorder (demo data)'),
      ),
    );
  } else {
    showComingIn(context, tool.label, tool.slice);
  }
}

/// Canvas ratios from blueprint §5. Selecting one really re-shapes the
/// preview stage (shell state); rendering into it is the I2 GPU
/// shader preview once import/decode supplies source frames.
const _ratios = <String, double>{
  '9:16': 9 / 16,
  '16:9': 16 / 9,
  '1:1': 1,
  '4:5': 4 / 5,
};

/// Editor shell (S4+S6): preview stage, real multi-track timeline
/// (demo data until S5 import), bottom
/// toolbar on phone, side inspector on tablet/desktop, export button.
/// No fake playback/editing — unbuilt actions name their slice.
class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key});

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  String _ratio = '9:16';

  @override
  Widget build(BuildContext context) {
    final layout = TcBreakpoints.of(context);
    return Scaffold(
      key: Key('editor-${layout.name}'),
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: 'Back to home',
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const Text('Untitled project', style: TcType.title),
        actions: [
          IconButton(
            icon: const Icon(Icons.undo),
            tooltip: 'Undo',
            onPressed: () => showComingIn(context, 'Undo/redo', 'S2'),
          ),
          IconButton(
            icon: const Icon(Icons.redo),
            tooltip: 'Redo',
            onPressed: () => showComingIn(context, 'Undo/redo', 'S2'),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: TcSpacing.sm),
            child: FilledButton.icon(
              key: const Key('export-button'),
              onPressed: () => showComingIn(context, 'Export', 'S8'),
              icon: const Icon(Icons.ios_share, size: 18),
              label: const Text('Export'),
            ),
          ),
        ],
      ),
      body: layout.isPhone
          ? Column(
              children: [
                Expanded(child: _PreviewStage(ratio: _ratios[_ratio]!)),
                _RatioBar(
                  selected: _ratio,
                  onSelected: (r) => setState(() => _ratio = r),
                ),
                const TimelineWidget(),
              ],
            )
          : Row(
              children: [
                Expanded(
                  child: Column(
                    children: [
                      Expanded(child: _PreviewStage(ratio: _ratios[_ratio]!)),
                      _RatioBar(
                        selected: _ratio,
                        onSelected: (r) => setState(() => _ratio = r),
                      ),
                      const TimelineWidget(),
                    ],
                  ),
                ),
                const VerticalDivider(width: 1),
                _Inspector(layout: layout),
              ],
            ),
      bottomNavigationBar: layout.isPhone ? const _BottomToolbar() : null,
    );
  }
}

class _PreviewStage extends StatelessWidget {
  const _PreviewStage({required this.ratio});
  final double ratio;

  @override
  Widget build(BuildContext context) {
    // I2: the stage renders the export graph through the GPU shader
    // preview. No source frame exists until import/decode integration
    // supplies one, so the widget shows its honest unsupported state
    // (never a fake or unfiltered preview).
    final canvasHeight = 720;
    final canvasWidth = (canvasHeight * ratio).round() ~/ 2 * 2;
    final graph = RenderGraph(
      source: const SourceClip(
        // Placeholder until import supplies a real clip path.
        inputPath: 'import-pending',
        width: 1280,
        height: 720,
        duration: Duration(seconds: 1),
        hasAudio: false,
      ),
      canvas: RenderCanvas(width: canvasWidth, height: canvasHeight),
    );
    return Container(
      key: const Key('preview-stage'),
      color: TcColors.carbon900,
      alignment: Alignment.center,
      padding: const EdgeInsets.all(TcSpacing.md),
      child: AspectRatio(
        aspectRatio: ratio,
        child: Container(
          decoration: BoxDecoration(
            color: TcColors.carbon700,
            borderRadius: BorderRadius.circular(TcRadius.md),
            border: Border.all(color: TcColors.carbon500),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              TongCutGpuPreview(graph: graph),
              Positioned(
                right: TcSpacing.sm,
                bottom: TcSpacing.sm,
                child: IconButton.filled(
                  key: const Key('play-button'),
                  icon: const Icon(Icons.play_arrow),
                  tooltip: 'Play',
                  onPressed: () =>
                      showComingIn(context, 'Playback', 'import/decode'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RatioBar extends StatelessWidget {
  const _RatioBar({required this.selected, required this.onSelected});
  final String selected;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: TcSpacing.md,
        vertical: TcSpacing.sm,
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Text('Canvas', style: TcType.label),
            const SizedBox(width: TcSpacing.sm),
            for (final r in _ratios.keys) ...[
              ChoiceChip(
                label: Text(r),
                selected: r == selected,
                onSelected: (_) => onSelected(r),
              ),
              const SizedBox(width: TcSpacing.xs),
            ],
          ],
        ),
      ),
    );
  }
}

/// Phone: CapCut-style bottom tool strip (own icons/labels).
class _BottomToolbar extends StatelessWidget {
  const _BottomToolbar();

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('bottom-toolbar'),
      color: TcColors.carbon700,
      child: SafeArea(
        child: SizedBox(
          height: 72,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: TcSpacing.sm),
            itemCount: _tools.length,
            separatorBuilder: (_, _) => const SizedBox(width: TcSpacing.xs),
            itemBuilder: (context, i) {
              final tool = _tools[i];
              return InkWell(
                borderRadius: BorderRadius.circular(TcRadius.md),
                onTap: () => _toolTap(context, tool),
                child: SizedBox(
                  width: 64,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Icon(tool.icon, color: TcColors.textPrimary),
                      const SizedBox(height: TcSpacing.xs),
                      Text(tool.label, style: TcType.label),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Tablet/desktop: side inspector with the same tools plus properties
/// placeholder (real property panels arrive with their feature slices).
class _Inspector extends StatelessWidget {
  const _Inspector({required this.layout});
  final TcLayout layout;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      key: const Key('side-inspector'),
      width: layout.isDesktop ? 300 : 240,
      child: ListView(
        padding: const EdgeInsets.all(TcSpacing.md),
        children: [
          const Text('Tools', style: TcType.headline),
          const SizedBox(height: TcSpacing.sm),
          for (final tool in _tools)
            ListTile(
              dense: true,
              leading: Icon(tool.icon, color: TcColors.matteLemon),
              title: Text(tool.label),
              trailing: Text(tool.slice, style: TcType.caption),
              onTap: () => _toolTap(context, tool),
            ),
          const Divider(),
          const Text('Properties', style: TcType.title),
          const SizedBox(height: TcSpacing.xs),
          const Text(
            'Select a clip on the timeline. Property panels arrive with '
            'their feature slices (S7+).',
            style: TcType.bodySecondary,
          ),
        ],
      ),
    );
  }
}
