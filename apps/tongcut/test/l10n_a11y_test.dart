import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/design/tokens.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/l10n/app_locale.dart';
import 'package:tongcut/main.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut/screens/settings_screen.dart';
import 'package:tongcut/settings/app_settings.dart';
import 'package:tongcut_l10n/tongcut_l10n.dart';

/// Slice 13: full EN/PA/HI catalog coverage (no English fallbacks)
/// + accessibility code (semantics, touch targets, large text,
/// contrast, focus). Device screen-reader traversal and
/// native-speaker review remain NOT RUN (external gates).

/// Entries that legitimately stay identical in every locale:
/// brand, example paths, format/technical tokens and punctuation
/// fragments. Anything else without Gurmukhi/Devanagari is an
/// untranslated English fallback and fails parity.
const _scriptExempt = <String>{
  '/home/you/Videos/clip.mp4',
  '/home/you/luts/my-look.cube',
  '/home/you/Pictures/photo.jpg',
  '/home/you/captions.srt',
  '/home/you/captions.vtt',
  '/home/you/Videos',
  '1080x1080 1:1 30fps MP4',
  '720x1280 9:16 30fps MP4',
  '1080x1920 9:16 30fps MP4',
  '1080p 30fps WebM (VP9)',
  '{0} kbps',
  '{0} fps',
  '{0}s',
  '{0}x',
  '{0}x{1}',
  '{0} px/s',
  '{0}s · {1}{2} · {3}',
  '{0} · {1}s · {2} · {3}',
  '{0}s / {1}s',
  '{0}: {1}{2}',
  '{0} v{1} ({2}, API {3})',
  ' · {0} {1}s',
  ': {0}',
  ' · {0}',
  ', {0}',
  'BPM {0}',
  'LUT',
  'TongCut',
  'ProbeException: {0}{1}',
  'highshelf=f={0}:width_type=q:width={1}:g={2}',
  'lowshelf=f={0}:width_type=q:width={1}:g={2}',
  'thumb:t={0}ms:{1}x{2}:{3}{4}',
  'x {0} · y {1}',
};

bool _hasGurmukhi(String v) => v.runes.any((r) => r >= 0x0A00 && r <= 0x0A7F);
bool _hasDevanagari(String v) => v.runes.any((r) => r >= 0x0900 && r <= 0x097F);

/// Parses a Dart single-quoted string (with adjacent concatenation)
/// at [start] in [source]; returns the template with interpolations
/// normalised to {0}, {1}, ... and the end offset.
(String, int) _parseTemplate(String source, int start) {
  var i = start;
  final out = StringBuffer();
  var arg = 0;
  while (true) {
    // One literal.
    i++; // opening quote
    while (i < source.length) {
      final c = source[i];
      if (c == '\\') {
        final n = source[i + 1];
        out.write(switch (n) {
          'n' => '\n',
          't' => '\t',
          _ => n,
        });
        i += 2;
      } else if (c == "'") {
        i++;
        break;
      } else if (c == r'$' && i + 1 < source.length && source[i + 1] == '{') {
        var depth = 0;
        var j = i + 1;
        while (j < source.length) {
          if (source[j] == '{') depth++;
          if (source[j] == '}') {
            depth--;
            if (depth == 0) break;
          }
          if (source[j] == "'") {
            j++;
            while (j < source.length && source[j] != "'") {
              if (source[j] == '\\') j++;
              j++;
            }
          }
          j++;
        }
        out.write('{$arg}');
        arg++;
        i = j + 1;
      } else if (c == r'$') {
        final m = RegExp(r'\$[A-Za-z_][A-Za-z0-9_]*').matchAsPrefix(source, i);
        if (m != null) {
          out.write('{$arg}');
          arg++;
          i = m.end;
        } else {
          out.write(c);
          i++;
        }
      } else {
        out.write(c);
        i++;
      }
    }
    // Adjacent literal?
    var k = i;
    while (k < source.length && ' \t\r\n'.contains(source[k])) {
      k++;
    }
    if (source.startsWith('//', k)) {
      final nl = source.indexOf('\n', k);
      k = nl < 0 ? source.length : nl + 1;
      while (k < source.length && ' \t\r\n'.contains(source[k])) {
        k++;
      }
    }
    if (k < source.length && source[k] == "'") {
      i = k;
      continue;
    }
    return (out.toString(), i);
  }
}

List<File> _libFiles() =>
    Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))
        .toList();

void main() {
  group('catalog parity (EN/PA/HI, no English fallback)', () {
    test('every entry: PA+HI non-empty, placeholders match, script', () {
      expect(uiStringCatalog.length, greaterThan(1400));
      final failures = <String>[];
      for (final entry in uiStringCatalog.entries) {
        final en = entry.key;
        final placeholders = RegExp(r'\{\d+\}')
            .allMatches(en)
            .map((m) => m.group(0))
            .toSet();
        for (final (name, value, script) in [
          ('pa', entry.value.pa, _hasGurmukhi),
          ('hi', entry.value.hi, _hasDevanagari),
        ]) {
          if (value.trim().isEmpty) failures.add('$name empty: $en');
          final got = RegExp(r'\{\d+\}')
              .allMatches(value)
              .map((m) => m.group(0))
              .toSet();
          if (got.length != placeholders.length ||
              !got.containsAll(placeholders)) {
            failures.add('$name placeholders $got != $placeholders: $en');
          }
          if (!_scriptExempt.contains(en) && !script(value)) {
            failures.add('$name no script (English fallback?): $en -> $value');
          }
        }
      }
      expect(failures, isEmpty, reason: failures.take(20).join('\n'));
    });

    test('consistency audit: digits/whitespace/punctuation/script', () {
      // Slice D audit rules beyond placeholder/script presence:
      // numbers, leading/trailing space, ?/! counts and terminal
      // punctuation must match the English source; PA must not
      // contain Devanagari letters (the danda । is the one shared
      // mark, present in the bundled Gurmukhi font cmap) and HI
      // must not contain Gurmukhi; placeholder multiplicity must
      // match exactly, not just the placeholder set.
      final failures = <String>[];
      String terminal(String v) {
        final t = v.trimRight();
        if (t.isEmpty) return '';
        final last = t[t.length - 1];
        return '.!?।'.contains(last) ? last : '';
      }

      for (final entry in uiStringCatalog.entries) {
        final en = entry.key;
        for (final (name, value) in [
          ('pa', entry.value.pa),
          ('hi', entry.value.hi),
        ]) {
          if (en.startsWith(' ') != value.startsWith(' ') ||
              en.endsWith(' ') != value.endsWith(' ')) {
            failures.add('$name whitespace parity: $en -> $value');
          }
          final enDigits =
              RegExp(r'\d+(?:\.\d+)?')
                  .allMatches(en.replaceAll(RegExp(r'\{\d+\}'), ''))
                  .map((m) => m.group(0))
                  .toList()
                ..sort();
          final valueDigits =
              RegExp(r'\d+(?:\.\d+)?')
                  .allMatches(value.replaceAll(RegExp(r'\{\d+\}'), ''))
                  .map((m) => m.group(0))
                  .toList()
                ..sort();
          if (enDigits.join(',') != valueDigits.join(',')) {
            failures.add('$name digits $enDigits != $valueDigits: $en');
          }
          if ('?'.allMatches(en).length != '?'.allMatches(value).length ||
              '!'.allMatches(en).length != '!'.allMatches(value).length) {
            failures.add('$name ?/! count: $en -> $value');
          }
          final enTerm = terminal(en);
          final valueTerm = terminal(value);
          if ((enTerm == '.' || enTerm == '।') &&
              !(valueTerm == '.' || valueTerm == '।')) {
            failures.add('$name terminal punctuation: $en -> $value');
          }
          if (enTerm == '' && (valueTerm == '.' || valueTerm == '।')) {
            failures.add('$name added terminal punctuation: $en');
          }
          final enPh = RegExp(
            r'\{\d+\}',
          ).allMatches(en).map((m) => m.group(0)).toList()..sort();
          final valuePh = RegExp(
            r'\{\d+\}',
          ).allMatches(value).map((m) => m.group(0)).toList()..sort();
          if (enPh.join(',') != valuePh.join(',')) {
            failures.add('$name placeholder multiplicity: $en');
          }
          if (name == 'pa' && _hasDevanagari(value.replaceAll('।', ''))) {
            failures.add('pa contains Devanagari letters: $en -> $value');
          }
          if (name == 'hi' && _hasGurmukhi(value)) {
            failures.add('hi contains Gurmukhi: $en -> $value');
          }
        }
      }
      expect(failures, isEmpty, reason: failures.take(20).join('\n'));
    });

    test('every bundled pack asset name + category is localised', () {
      // Slice D: library names shown via tKnown must resolve in
      // PA/HI instead of passing through as English. Installed
      // user packs keep the tKnown pass-through (their own names).
      final manifest = jsonDecode(
        File('../../assets/starter/manifest.json').readAsStringSync(),
      ) as Map<String, Object?>;
      final missing = <String>{};
      for (final raw in manifest['assets']! as List) {
        final asset = (raw as Map).cast<String, Object?>();
        final name = asset['name']! as String;
        if (!uiStringCatalog.containsKey(name)) missing.add(name);
        final meta = (asset['meta']! as Map).cast<String, Object?>();
        for (final key in ['category', 'mood']) {
          final value = meta[key];
          if (value is String &&
              value.isNotEmpty &&
              !uiStringCatalog.containsKey(value)) {
            missing.add(value);
          }
        }
      }
      expect(missing, isEmpty, reason: missing.take(20).join('\n'));
      expect(uiStringCatalog.length, greaterThan(1900));
    });

    test('UiStrings: translate, strict template, known, marker', () {
      const pa = UiStrings(TongLocale.pa);
      const hi = UiStrings(TongLocale.hi);
      const en = UiStrings(TongLocale.en);
      expect(en('Cancel'), 'Cancel');
      expect(pa('Cancel'), isNot('Cancel'));
      expect(_hasGurmukhi(pa('Cancel')), isTrue);
      expect(_hasDevanagari(hi('Cancel')), isTrue);
      // Missing key: honest marker, never silent English.
      expect(pa('No such string xyz'), startsWith('⟦?⟧'));
      expect(hi('No such string xyz'), startsWith('⟦?⟧'));
      // Already-rendered status localises by template match; the
      // user/technical argument is preserved verbatim.
      final status = pa.strict(
        'Imported clip.mp4 (video, 0:06, '
        'copied into project storage) and added it to the timeline.',
      );
      expect(_hasGurmukhi(status), isTrue);
      expect(status, contains('clip.mp4'));
      expect(status, isNot(contains('copied into project storage')));
      // Unmatched technical detail: marker + original, not silent.
      expect(pa.strict('ffmpeg: Invalid data found'), startsWith('⟦?⟧'));
      // User content passes through known(); built-ins translate.
      expect(pa.known('My Wedding Film'), 'My Wedding Film');
      expect(_hasGurmukhi(pa.known('Untitled project')), isTrue);
      expect(_hasGurmukhi(pa.known('Beat 3')), isTrue);
    });
  });

  group('source coverage scan', () {
    test('every context.t literal exists in the catalog', () {
      final missing = <String>[];
      var count = 0;
      for (final file in _libFiles()) {
        final source = file.readAsStringSync();
        for (final m in RegExp(r"context\.t\(\s*'").allMatches(source)) {
          final (template, _) = _parseTemplate(source, m.end - 1);
          count++;
          if (!uiStringCatalog.containsKey(template)) {
            missing.add('${file.path}: $template');
          }
        }
      }
      expect(count, greaterThan(500));
      expect(missing, isEmpty, reason: missing.take(20).join('\n'));
    });

    test('no hardcoded user-facing literals outside the allowlist', () {
      // Data-label definitions (effect/clip/track labels) stay as
      // English source keys and are localised at display via
      // tKnown; they must still exist in the catalog. Example
      // paths / sample caption content / the app title are the
      // only non-catalog literals allowed.
      const dataLabelFiles = {
        'lib/editor/audio_depth2.dart',
        'lib/editor/effect_library.dart',
        'lib/editor/effect_plugin.dart',
        'lib/editor/editor_controller.dart',
        'lib/editor/export_planner.dart',
        'lib/home/template_catalog.dart',
        'lib/home/user_template.dart',
        'lib/share/share_sheet.dart',
      };
      final violations = <String>[];
      final pattern = RegExp(
        r"(Text\(|label:|tooltip:|hintText:|labelText:|helperText:|"
        r"errorText:|semanticsLabel:|subtitle:|title:|emptyText:)"
        r"\s*(?:const\s+)?'",
      );
      for (final file in _libFiles()) {
        final source = file.readAsStringSync();
        for (final m in pattern.allMatches(source)) {
          final (template, _) = _parseTemplate(source, m.end - 1);
          if (!RegExp(r'[A-Za-z]').hasMatch(template)) continue;
          if (template.startsWith('/home/you') ||
              template.startsWith('WEBVTT') ||
              template.contains('-->') ||
              template == 'TongCut') {
            continue;
          }
          if (dataLabelFiles.contains(file.path) &&
              uiStringCatalog.containsKey(template)) {
            continue;
          }
          violations.add('${file.path}: ${m.group(1)} $template');
        }
      }
      expect(violations, isEmpty, reason: violations.take(20).join('\n'));
    });

    test('every controller _setStatus template is in the catalog', () {
      final source = File('lib/editor/editor_controller.dart')
          .readAsStringSync();
      final missing = <String>[];
      var count = 0;
      for (final m in RegExp(r"_setStatus\(\s*'").allMatches(source)) {
        final (template, _) = _parseTemplate(source, m.end - 1);
        count++;
        if (!uiStringCatalog.containsKey(template)) {
          missing.add(template);
        }
      }
      // Ternary branches inside _setStatus(...) too.
      for (final m in RegExp(r'_setStatus\(').allMatches(source)) {
        var depth = 0;
        var i = source.indexOf('(', m.start);
        while (i < source.length) {
          final c = source[i];
          if (c == "'") {
            final (template, end) = _parseTemplate(source, i);
            if (RegExp(r'[A-Za-z]').hasMatch(template) &&
                !uiStringCatalog.containsKey(template)) {
              missing.add(template);
            }
            i = end;
            continue;
          }
          if (c == '(') depth++;
          if (c == ')') {
            depth--;
            if (depth == 0) break;
          }
          i++;
        }
      }
      expect(count, greaterThan(200));
      expect(
        missing.toSet(),
        isEmpty,
        reason: missing.toSet().take(20).join('\n'),
      );
    });
  });

  group('locale rendering (PA/HI, no English fallback strings)', () {
    Future<void> pumpLocale(WidgetTester tester, TongLocale locale) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final controller = AppLocaleController(initial: locale);
      addTearDown(controller.dispose);
      await tester.pumpWidget(TongCutApp(localeController: controller));
      await tester.pumpAndSettle();
    }

    testWidgets('home in Punjabi (Gurmukhi)', (tester) async {
      await pumpLocale(tester, TongLocale.pa);
      expect(find.text('ਨਵਾਂ ਪ੍ਰੋਜੈਕਟ'), findsWidgets);
      expect(find.text('New project'), findsNothing);
      expect(find.text('Templates'), findsNothing);
      expect(find.text('Photo editor'), findsNothing);
      expect(find.textContaining('⟦?⟧'), findsNothing);
    });

    testWidgets('home in Hindi (Devanagari)', (tester) async {
      await pumpLocale(tester, TongLocale.hi);
      expect(find.text('नया प्रोजेक्ट'), findsWidgets);
      expect(find.text('New project'), findsNothing);
      expect(find.text('Templates'), findsNothing);
      expect(find.textContaining('⟦?⟧'), findsNothing);
    });

    testWidgets('editor chrome in Punjabi: tools + status localised', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final locale = AppLocaleController(initial: TongLocale.pa);
      addTearDown(locale.dispose);
      await tester.pumpWidget(
        TongCutApp(localeController: locale, home: const EditorScreen()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.textContaining('⟦?⟧'), findsNothing);
      // Status line is the localised initial status, not English.
      final status = tester.widget<Text>(
        find.byKey(const Key('editor-status')),
      );
      expect(status.data, isNot(contains('Import media or add')));
      expect(_hasGurmukhi(status.data ?? ''), isTrue);
    });

    testWidgets('language switch re-renders without restart', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final locale = AppLocaleController();
      addTearDown(locale.dispose);
      await tester.pumpWidget(TongCutApp(localeController: locale));
      await tester.pumpAndSettle();
      expect(find.text('New project'), findsWidgets);
      locale.setLocale(TongLocale.hi);
      await tester.pumpAndSettle();
      expect(find.text('नया प्रोजेक्ट'), findsWidgets);
      expect(find.text('New project'), findsNothing);
    });
  });

  group('accessibility code', () {
    double luminance(Color c) {
      double channel(double v) => v <= 0.03928
          ? v / 12.92
          : math.pow((v + 0.055) / 1.055, 2.4) as double;
      return 0.2126 * channel(c.r) +
          0.7152 * channel(c.g) +
          0.0722 * channel(c.b);
    }

    double contrast(Color a, Color b) {
      final la = luminance(a);
      final lb = luminance(b);
      return (math.max(la, lb) + 0.05) / (math.min(la, lb) + 0.05);
    }

    test('contrast: Matte Lemon only on carbon, text AA on surfaces', () {
      // Lemon on carbon passes AAA; lemon on white is banned.
      expect(contrast(TcColors.matteLemon, TcColors.carbon800), greaterThan(7));
      expect(
        contrast(TcColors.onMatteLemon, TcColors.matteLemon),
        greaterThan(7),
      );
      for (final surface in [
        TcColors.carbon900,
        TcColors.carbon800,
        TcColors.carbon700,
        TcColors.carbon600,
        TcColors.carbon500,
      ]) {
        expect(contrast(TcColors.textPrimary, surface), greaterThan(4.5));
        expect(contrast(TcColors.textSecondary, surface), greaterThan(4.5));
        expect(
          contrast(TcColors.textMuted, surface),
          greaterThan(4.5),
          reason: 'textMuted on $surface',
        );
        expect(contrast(TcColors.matteLemon, surface), greaterThan(4.5));
      }
      final chip = tongCutTheme().chipTheme;
      expect(chip.selectedColor, TcColors.matteLemon);
      expect(chip.secondaryLabelStyle?.color, TcColors.onMatteLemon);
    });

    test('theme touch targets: padded, buttons >= 48dp', () {
      final theme = tongCutTheme();
      expect(theme.materialTapTargetSize, MaterialTapTargetSize.padded);
      expect(
        theme.iconButtonTheme.style?.minimumSize?.resolve({}),
        const Size(48, 48),
      );
    });

    testWidgets('home icon button is >=48dp with a semantics label', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(const TongCutApp());
      await tester.pumpAndSettle();
      final size = tester.getSize(find.byKey(const Key('home-settings')));
      expect(size.width, greaterThanOrEqualTo(48));
      expect(size.height, greaterThanOrEqualTo(48));
      expect(find.byTooltip('Settings'), findsOneWidget);
      // Heading semantics on the app title.
      final semantics = tester.getSemantics(find.text('TongCut'));
      expect(semantics.flagsCollection.isHeader, isTrue);
      handle.dispose();
    });

    testWidgets('large text 2x: home + settings, no overflow', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(2)),
          child: TongCutApp(),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final locale = AppLocaleController();
      final settings = AppSettingsController();
      addTearDown(locale.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: MaterialApp(
            theme: tongCutTheme(),
            home: SettingsScreen(
              localeController: locale,
              settingsController: settings,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });

    testWidgets('large text 2x: editor shell, no overflow', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: MaterialApp(theme: tongCutTheme(), home: const EditorScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    });

    testWidgets('keyboard focus traversal reaches settings controls', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final locale = AppLocaleController();
      final settings = AppSettingsController();
      addTearDown(locale.dispose);
      addTearDown(settings.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: tongCutTheme(),
          home: SettingsScreen(
            localeController: locale,
            settingsController: settings,
          ),
        ),
      );
      await tester.pumpAndSettle();
      // Tab through from a focused control: focus must move
      // (not trapped on one control).
      await tester.tap(find.byKey(const Key('language-option-en')));
      await tester.pumpAndSettle();
      final seen = <String>{};
      for (var i = 0; i < 12; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
        final node = FocusManager.instance.primaryFocus;
        seen.add('${node?.hashCode}:${node?.context?.widget.runtimeType}');
      }
      expect(seen.length, greaterThan(3));
    });

    test('controller status templates localise (sample, all locales)', () {
      final controller = EditorController();
      addTearDown(controller.dispose);
      expect(controller.status, contains('Import media'));
      const pa = UiStrings(TongLocale.pa);
      expect(_hasGurmukhi(pa.strict(controller.status)), isTrue);
    });
  });
}
