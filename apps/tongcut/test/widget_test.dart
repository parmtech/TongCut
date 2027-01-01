import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/design/tokens.dart';
import 'package:tongcut/main.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/screens/templates_screen.dart';

Future<void> pumpAt(WidgetTester tester, Size size, [Widget? home]) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    home == null
        ? const TongCutApp()
        : MaterialApp(theme: tongCutTheme(), home: home),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('design tokens', () {
    test('Matte Lemon brand colour is exact', () {
      expect(TcColors.matteLemon, const Color(0xFFE8E277));
    });

    test('selected chip label is dark on Matte Lemon (contrast)', () {
      final chip = tongCutTheme().chipTheme;
      expect(chip.selectedColor, TcColors.matteLemon);
      expect(chip.secondaryLabelStyle?.color, TcColors.onMatteLemon);
      expect(chip.checkmarkColor, TcColors.onMatteLemon);
      // Unselected label stays light on carbon.
      expect(chip.labelStyle?.color, TcColors.textSecondary);
    });

    test('breakpoints: phone <600, tablet 600-1100, desktop >1100', () {
      expect(TcBreakpoints.ofWidth(320), TcLayout.phone);
      expect(TcBreakpoints.ofWidth(599), TcLayout.phone);
      expect(TcBreakpoints.ofWidth(600), TcLayout.tablet);
      expect(TcBreakpoints.ofWidth(1100), TcLayout.tablet);
      expect(TcBreakpoints.ofWidth(1101), TcLayout.desktop);
      expect(TcBreakpoints.ofWidth(1920), TcLayout.desktop);
    });
  });

  group('home at 3 sizes', () {
    testWidgets('phone 390x844: entries, drafts, bottom nav', (tester) async {
      await pumpAt(tester, const Size(390, 844));
      expect(find.byKey(const Key('home-phone')), findsOneWidget);
      expect(find.text('TongCut'), findsOneWidget);
      expect(find.byKey(const Key('entry-new-project')), findsOneWidget);
      expect(find.byKey(const Key('entry-templates')), findsOneWidget);
      expect(find.byKey(const Key('entry-photo')), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Drafts'), 200);
      expect(find.text('Drafts'), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.byKey(const Key('home-side-nav')), findsNothing);
    });

    testWidgets('tablet 834x1112: no bottom nav, no side nav', (tester) async {
      await pumpAt(tester, const Size(834, 1112));
      expect(find.byKey(const Key('home-tablet')), findsOneWidget);
      expect(find.byKey(const Key('entry-new-project')), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
      expect(find.byKey(const Key('home-side-nav')), findsNothing);
    });

    testWidgets('desktop 1440x900: side nav present', (tester) async {
      await pumpAt(tester, const Size(1440, 900));
      expect(find.byKey(const Key('home-desktop')), findsOneWidget);
      expect(find.byKey(const Key('home-side-nav')), findsOneWidget);
      expect(find.byType(NavigationBar), findsNothing);
    });
  });

  group('editor at 3 sizes', () {
    testWidgets('phone: preview, timeline, bottom toolbar, export', (
      tester,
    ) async {
      await pumpAt(tester, const Size(390, 844), const EditorScreen());
      expect(find.byKey(const Key('editor-phone')), findsOneWidget);
      expect(find.byKey(const Key('preview-stage')), findsOneWidget);
      expect(find.byKey(const Key('timeline-widget')), findsOneWidget);
      expect(find.byKey(const Key('bottom-toolbar')), findsOneWidget);
      expect(find.byKey(const Key('side-inspector')), findsNothing);
      expect(find.byKey(const Key('export-button')), findsOneWidget);
      for (final label in ['Video', 'Text', 'Audio']) {
        expect(find.text(label), findsWidgets, reason: label);
      }
    });

    testWidgets('tablet: side inspector, no bottom toolbar', (tester) async {
      await pumpAt(tester, const Size(834, 1112), const EditorScreen());
      expect(find.byKey(const Key('editor-tablet')), findsOneWidget);
      expect(find.byKey(const Key('side-inspector')), findsOneWidget);
      expect(find.byKey(const Key('bottom-toolbar')), findsNothing);
      expect(find.byKey(const Key('export-button')), findsOneWidget);
    });

    testWidgets('desktop: side inspector, no bottom toolbar', (tester) async {
      await pumpAt(tester, const Size(1440, 900), const EditorScreen());
      expect(find.byKey(const Key('editor-desktop')), findsOneWidget);
      expect(find.byKey(const Key('side-inspector')), findsOneWidget);
      expect(find.byKey(const Key('bottom-toolbar')), findsNothing);
      expect(find.text('Properties'), findsOneWidget);
    });
  });

  group('navigation and honesty', () {
    testWidgets('new project opens media picker first, back returns home', (
      tester,
    ) async {
      await pumpAt(tester, const Size(390, 844));
      await tester.tap(find.byKey(const Key('entry-new-project')));
      await tester.pumpAndSettle();
      // Slice 19: picker grid first, not an empty editor.
      expect(find.byKey(const Key('media-picker')), findsOneWidget);
      expect(find.byType(EditorScreen), findsNothing);

      await tester.tap(find.byKey(const Key('picker-back')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('media-picker')), findsNothing);
      expect(find.byKey(const Key('entry-new-project')), findsOneWidget);
    });

    testWidgets('templates entry opens the real K4 templates screen (L2)', (
      tester,
    ) async {
      await pumpAt(tester, const Size(390, 844));
      await tester.tap(find.byKey(const Key('entry-templates')));
      // Templates load real bundled assets; pumpAndSettle can
      // time out on the loading spinner under fake async, so
      // wait in real async for the grid (slice D: 64 templates).
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 100));
        if (find.byKey(const Key('templates-grid')).evaluate().isNotEmpty) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
      }
      expect(find.byType(TemplatesScreen), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('templates-search')),
        'quick reel',
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Quick Reel'),
        200,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('templates-scroll')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      expect(find.text('Quick Reel'), findsOneWidget);
    });

    testWidgets('export opens the real export dialog (I1)', (tester) async {
      await pumpAt(tester, const Size(390, 844), const EditorScreen());
      await tester.tap(find.byKey(const Key('export-button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('export-path-field')), findsOneWidget);
      expect(find.byKey(const Key('export-confirm')), findsOneWidget);
      // 720p appears in the resolution chips and again in the
      // cover-size chips (export-completion slice).
      expect(find.byKey(const Key('export-tier-720p')), findsOneWidget);
      expect(find.text('720p'), findsWidgets);
    });

    testWidgets('editor starts empty and honest, import/sample present', (
      tester,
    ) async {
      await pumpAt(tester, const Size(390, 844), const EditorScreen());
      expect(find.byKey(const Key('import-button')), findsOneWidget);
      expect(find.byKey(const Key('sample-button')), findsOneWidget);
      expect(find.byKey(const Key('media-bin')), findsNothing);
      final status = tester
          .widget<Text>(find.byKey(const Key('editor-status')))
          .data!;
      expect(status, contains('Import media or add a sample clip'));
    });

    testWidgets('canvas sheet ratio re-shapes preview stage', (tester) async {
      await pumpAt(tester, const Size(834, 1112), const EditorScreen());
      AspectRatio stage() => tester.widget<AspectRatio>(
        find.descendant(
          of: find.byKey(const Key('preview-stage')),
          matching: find.byType(AspectRatio),
        ),
      );
      expect(stage().aspectRatio, closeTo(9 / 16, 0.001));
      // Slice 19: ratio lives in the Canvas sheet, no permanent row.
      expect(find.widgetWithText(ChoiceChip, '16:9'), findsNothing);
      await tester.tap(find.text('Canvas').first);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('canvas-ratio-16:9')));
      await tester.pumpAndSettle();
      expect(stage().aspectRatio, closeTo(16 / 9, 0.001));
    });
  });
}
