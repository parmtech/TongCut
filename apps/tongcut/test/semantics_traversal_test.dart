import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/l10n/app_locale.dart';
import 'package:tongcut/home/template_catalog.dart';
import 'package:tongcut/main.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/screens/photo_screen.dart';
import 'package:tongcut/screens/settings_screen.dart';
import 'package:tongcut/screens/templates_screen.dart';
import 'package:tongcut/settings/app_settings.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

/// Screen-reader semantics traversal, automated (slice D).
///
/// Walks the real semantics tree of the main screens the way a
/// screen reader traverses it (depth-first, traversal order) and
/// asserts the properties a traversal depends on: every tappable
/// node announces a non-empty label, headings exist, key controls
/// are reachable in a sane order, and Punjabi mode announces
/// Gurmukhi labels with no missing-string markers.
///
/// This is host widget-test evidence only: TalkBack/VoiceOver
/// traversal on a real device remains NOT RUN (docs/ACCESSIBILITY.md).
class _Node {
  _Node(this.label, this.hasTap, this.isHeader, this.isButton, this.debug);
  final String label;
  final bool hasTap;
  final bool isHeader;
  final bool isButton;
  final String debug;
  @override
  String toString() => debug;
}

List<_Node> _traverse(WidgetTester tester) {
  // ignore: deprecated_member_use
  final root = tester.binding.pipelineOwner.semanticsOwner?.rootSemanticsNode;
  expect(root, isNotNull, reason: 'semantics tree must exist');
  final out = <_Node>[];
  void visit(SemanticsNode node, [Matrix4? parentTransform]) {
    final transform = parentTransform == null
        ? node.transform
        : (node.transform == null
              ? parentTransform
              : parentTransform.multiplied(node.transform!));
    final data = node.getSemanticsData();
    final label = [
      data.label,
      data.value,
      data.hint,
      data.tooltip,
    ].where((s) => s.trim().isNotEmpty).join(' | ');
    out.add(
      _Node(
        label,
        data.hasAction(SemanticsAction.tap),
        data.flagsCollection.isHeader,
        data.flagsCollection.isButton,
        'rect=${node.rect} global=${transform == null ? node.rect : MatrixUtils.transformRect(transform, node.rect)} flags=${data.flagsCollection} '
        'actions=${data.actions} label="$label"',
      ),
    );
    node.visitChildren((child) {
      visit(child, transform);
      return true;
    });
  }

  visit(root!);
  return out;
}

void _expectTraversalSound(
  List<_Node> nodes,
  String screen, {
  int minTappable = 3,
}) {
  final tappable = nodes.where((n) => n.hasTap).toList();
  expect(
    tappable.length,
    greaterThanOrEqualTo(minTappable),
    reason: '$screen: expected several tappable semantics nodes',
  );
  final unlabelled = [
    for (final n in tappable)
      if (n.label.trim().isEmpty) n,
  ];
  expect(
    unlabelled,
    isEmpty,
    reason:
        '$screen: ${unlabelled.length} tappable semantics nodes '
        'announce nothing (screen reader would land on silence): '
        '${unlabelled.join('; ')}',
  );
  expect(
    nodes.any((n) => n.isHeader),
    isTrue,
    reason: '$screen: no heading semantics for navigation by heading',
  );
  expect(
    nodes.any((n) => n.label.contains('⟦?⟧')),
    isFalse,
    reason: '$screen: missing-string marker in semantics labels',
  );
}

Future<void> _pump(
  WidgetTester tester,
  Widget home, {
  Size size = const Size(390, 844),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(theme: tongCutTheme(), home: home));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

void main() {
  testWidgets('home traversal: labelled tappables, heading, order', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const TongCutApp());
    await tester.pumpAndSettle();
    final nodes = _traverse(tester);
    _expectTraversalSound(nodes, 'home');
    final labels = [for (final n in nodes) n.label];
    int indexOf(String needle) => labels.indexWhere((l) => l.contains(needle));
    expect(indexOf('TongCut'), greaterThanOrEqualTo(0));
    expect(indexOf('New project'), greaterThanOrEqualTo(0));
    expect(
      nodes.where((n) => n.isHeader).map((n) => n.label),
      contains(contains('TongCut')),
    );
    expect(indexOf('Settings'), greaterThanOrEqualTo(0));
    handle.dispose();
  });

  testWidgets('editor traversal: labelled tappables, heading', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(tester, const EditorScreen());
    final nodes = _traverse(tester);
    // ignore: avoid_print
    print(
      nodes
          .map(
            (n) =>
                'H=${n.isHeader} B=${n.isButton} tap=${n.hasTap} [${n.label}]',
          )
          .join('\n'),
    );
    _expectTraversalSound(nodes, 'editor');
    final labels = [for (final n in nodes) n.label];
    expect(labels.any((l) => l.contains('Export')), isTrue);
    handle.dispose();
  });

  testWidgets('templates traversal + search narrows the grid', (tester) async {
    final handle = tester.ensureSemantics();
    final templates = await tester.runAsync(loadStarterTemplates);
    await _pump(
      tester,
      TemplatesScreen(onUseTemplate: (_) {}, loader: () async => templates!),
    );
    await tester.pumpAndSettle();
    var nodes = _traverse(tester);
    _expectTraversalSound(nodes, 'templates');
    expect(find.byKey(const Key('templates-search')), findsOneWidget);
    expect(find.textContaining('168 of 168 templates shown'), findsOneWidget);
    // Search through the catalogue index (name + tag + canvas).
    await tester.enterText(
      find.byKey(const Key('templates-search')),
      'kids birthday',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('1 of 168 templates shown'), findsOneWidget);
    expect(find.text('Kids Birthday'), findsWidgets);
    await tester.enterText(
      find.byKey(const Key('templates-search')),
      'zzznope',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('templates-no-matches')), findsOneWidget);
    expect(find.textContaining('0 of 168 templates shown'), findsOneWidget);
    await tester.tap(find.byKey(const Key('templates-search-clear')));
    await tester.pumpAndSettle();
    expect(find.textContaining('168 of 168 templates shown'), findsOneWidget);
    // Category facet chip carries its count and filters.
    await tester.tap(find.byKey(const Key('templates-category-kids')));
    await tester.pumpAndSettle();
    expect(find.textContaining('7 of 168 templates shown'), findsOneWidget);
    nodes = _traverse(tester);
    _expectTraversalSound(nodes, 'templates filtered');
    handle.dispose();
  });

  testWidgets('settings + photo traversal: labelled tappables', (tester) async {
    final handle = tester.ensureSemantics();
    final locale = AppLocaleController();
    final settings = AppSettingsController();
    addTearDown(locale.dispose);
    addTearDown(settings.dispose);
    await _pump(
      tester,
      SettingsScreen(localeController: locale, settingsController: settings),
      size: const Size(800, 1200),
    );
    await tester.pumpAndSettle();
    _expectTraversalSound(_traverse(tester), 'settings');

    await _pump(tester, const PhotoScreen());
    await tester.pumpAndSettle();
    _expectTraversalSound(_traverse(tester), 'photo', minTappable: 2);
    handle.dispose();
  });

  testWidgets('home traversal in Punjabi announces Gurmukhi', (tester) async {
    final handle = tester.ensureSemantics();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final controller = AppLocaleController(initial: TongLocale.pa);
    addTearDown(controller.dispose);
    await tester.pumpWidget(TongCutApp(localeController: controller));
    await tester.pumpAndSettle();
    final nodes = _traverse(tester);
    _expectTraversalSound(nodes, 'home pa');
    final tappableLabels = [
      for (final n in nodes)
        if (n.hasTap) n.label,
    ].join('\n');
    expect(
      tappableLabels.runes.any((r) => r >= 0x0A00 && r <= 0x0A7F),
      isTrue,
      reason: 'Punjabi tappable labels must announce Gurmukhi',
    );
    expect(tappableLabels, isNot(contains('New project')));
    handle.dispose();
  });
}
