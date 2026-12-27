import 'package:tongcut_text/tongcut_text.dart';

import '../harness.dart';

TextLayer layer({
  String content = 'Hello',
  FontRef? font,
  TextAlignment alignment = TextAlignment.center,
  double opacity = 1,
  TextStroke? stroke,
  TextShadow? shadow,
  TextGlow? glow,
  TextBackground? background,
  double rotationDeg = 0,
  double letterSpacingPx = 0,
  TextAnimation? animationIn,
  TextAnimation? animationOut,
}) {
  return TextLayer(
    id: 't1',
    content: content,
    start: sec(1),
    end: ms(3500),
    font: font ?? FontRef(family: 'Noto Sans', filePath: '/fonts/NotoSans.ttf'),
    alignment: alignment,
    opacity: opacity,
    stroke: stroke,
    shadow: shadow,
    glow: glow,
    background: background,
    rotationDeg: rotationDeg,
    letterSpacingPx: letterSpacingPx,
    animationIn: animationIn,
    animationOut: animationOut,
  );
}

void runFfmpegSuite(Harness h) {
  h.test('drawtext escaping: quotes, colon, percent, Gurmukhi', () {
    h.expectEq(
      escapeDrawtextText("It's 10:30, 100% sure; [ok] \\ done = yes"),
      r"It\'s 10\:30\, 100%% sure\; \[ok\] \\ done \= yes",
    );
    // Gurmukhi passes through unchanged; only specials are escaped.
    h.expectEq(escapeDrawtextText('ਪੰਜਾਬੀ: 100% ਸੱਚ'), r'ਪੰਜਾਬੀ\: 100%% ਸੱਚ');
    h.expectEq(escapeDrawtextText('ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ'), 'ਸਤਿ ਸ੍ਰੀ ਅਕਾਲ');
    // Percent expansion syntax is neutralised, not passed through.
    h.expectEq(escapeDrawtextText('%{localtime}'), r'%%{localtime}');
    // Plain option values keep % literal (paths).
    h.expectEq(
      escapeFilterOptionValue(r"C:\fonts\100%\it's.ttf"),
      r"C\:\\fonts\\100%\\it\'s.ttf",
    );
    h.expectEq(quoteForShell("a'b"), r"'a'\''b'");
  });

  h.test('basic drawtext filter is exact, no warnings with fontfile', () {
    final result = buildDrawtextFilter(layer());
    h.expectEq(
      result.filter,
      r'drawtext=text=Hello:fontfile=/fonts/NotoSans.ttf:fontsize=48'
      r':fontcolor=0xFFFFFF:x=(w-text_w)*0.5:y=(h-text_h)*0.5'
      r':enable=gte(t\,1)*lt(t\,3.5)',
    );
    h.expectEq(result.warnings.length, 0);
  });

  h.test('drawtext with stroke/shadow/background and left alignment', () {
    final result = buildDrawtextFilter(
      layer(
        content: 'ਪੰਜਾਬੀ',
        alignment: TextAlignment.left,
        stroke: TextStroke(widthPx: 4, color: TextColor.black),
        shadow: TextShadow(offsetXPx: 3, offsetYPx: 3),
        background: TextBackground(
          color: const TextColor(0x99000000),
          paddingPx: 10,
        ),
      ),
    );
    h.expectTrue(result.filter.contains('text=ਪੰਜਾਬੀ:'));
    h.expectTrue(result.filter.contains('borderw=4:bordercolor=0x000000'));
    h.expectTrue(result.filter.contains('shadowx=3:shadowy=3'));
    h.expectTrue(result.filter.contains('shadowcolor=0x000000@0.600'));
    h.expectTrue(result.filter.contains('box=1:boxcolor=0x000000@0.600'));
    h.expectTrue(result.filter.contains('boxborderw=10'));
    h.expectTrue(result.filter.contains(':x=w*0.5:'));
    h.expectEq(result.warnings.length, 0);
  });

  h.test('family font lookup and bold/italic warn honestly', () {
    final result = buildDrawtextFilter(
      layer(
        font: FontRef(family: 'Noto Sans Gurmukhi', weight: 700, italic: true),
      ),
    );
    h.expectTrue(result.filter.contains('font=Noto Sans Gurmukhi'));
    h.expectEq(result.warnings.length, 2);
    h.expectTrue(result.warnings[0].contains('fontconfig'));
    h.expectTrue(result.warnings[1].contains('bold/italic'));
  });

  h.test('unrepresentable effects warn, never silently drop', () {
    final result = buildDrawtextFilter(
      layer(
        content: 'line one\nline two',
        glow: TextGlow(radiusPx: 12, color: TextColor.matteLemon),
        shadow: TextShadow(blurPx: 6),
        background: TextBackground(
          color: const TextColor(0x99000000),
          cornerRadiusPx: 16,
        ),
        rotationDeg: 15,
        letterSpacingPx: 2,
        animationIn: TextAnimation(
          type: TextAnimationType.pop,
          duration: ms(300),
        ),
        animationOut: TextAnimation(
          type: TextAnimationType.typewriter,
          duration: ms(300),
        ),
      ),
    );
    final joined = result.warnings.join('\n');
    h.expectTrue(joined.contains('glow'));
    h.expectTrue(joined.contains('shadow blur'));
    h.expectTrue(joined.contains('corner radius'));
    h.expectTrue(joined.contains('rotation'));
    h.expectTrue(joined.contains('letter spacing'));
    // pop + typewriter are represented now, not warned: pop scales
    // fontsize, typewriter chains stepped prefix segments.
    h.expectFalse(joined.contains('pop animation'));
    h.expectFalse(joined.contains('typewriter animation'));
    h.expectTrue(result.filter.contains('fontsize=48*((0.2+0.8*'));
    h.expectTrue(result.filter.contains('drawtext=text=line'));
    h.expectTrue(joined.contains('multi-line center alignment'));
    h.expectEq(result.warnings.length, 6);
  });

  h.test('fade in/out become alpha expression with easing', () {
    final result = buildDrawtextFilter(
      layer(
        opacity: 0.8,
        animationIn: TextAnimation(
          type: TextAnimationType.fade,
          duration: ms(500),
          easing: AnimationEasing.linear,
        ),
        animationOut: TextAnimation(
          type: TextAnimationType.fade,
          duration: ms(500),
          easing: AnimationEasing.easeOut,
        ),
      ),
    );
    h.expectTrue(
      result.filter.contains(
        r'alpha=0.8*(clip((t-1)/0.5\,0\,1))'
        r'*(1-pow(1-(clip((3.5-t)/0.5\,0\,1))\,2))',
      ),
      result.filter,
    );
    h.expectEq(result.warnings.length, 0);
  });

  h.test('slide animations offset x/y expressions', () {
    final up = buildDrawtextFilter(
      layer(
        animationIn: TextAnimation(
          type: TextAnimationType.slideUp,
          duration: ms(500),
          easing: AnimationEasing.linear,
          slideDistancePx: 80,
        ),
      ),
    );
    h.expectTrue(
      up.filter.contains(
        r':y=(h-text_h)*0.5+(((1-(clip((t-1)/0.5\,0\,1)))*80)):',
      ),
      up.filter,
    );
    final leftOut = buildDrawtextFilter(
      layer(
        animationOut: TextAnimation(
          type: TextAnimationType.slideLeft,
          duration: ms(500),
          easing: AnimationEasing.linear,
        ),
      ),
    );
    // Slide-left out ends displaced to the left (minus x offset).
    h.expectTrue(
      leftOut.filter.contains(r':x=(w-text_w)*0.5+(-((1-(clip((3.5-t)/0.5'),
      leftOut.filter,
    );
  });

  h.test('textfile mode avoids inline text escaping', () {
    final result = buildDrawtextFilter(
      layer(content: "It's tricky: 100%"),
      useTextFile: true,
      textFilePath: '/tmp/my text.txt',
    );
    h.expectTrue(
      result.filter.startsWith('drawtext=textfile=/tmp/my text.txt:'),
    );
    h.expectFalse(result.filter.contains('tricky'));
    h.expectThrows<ArgumentError>(
      () => buildDrawtextFilter(layer(), useTextFile: true),
      'textFilePath',
    );
  });

  h.test('subtitles filter escapes filename (drive colon, quote)', () {
    final result = buildSubtitlesFilter(
      filename: r"C:\My Videos\it's captions.srt",
    );
    h.expectEq(
      result.filter,
      r"subtitles=filename=C\:\\My Videos\\it\'s captions.srt",
    );
    h.expectEq(result.warnings.length, 0);
    h.expectThrows<ArgumentError>(
      () => buildSubtitlesFilter(filename: '  '),
      'filename',
    );
  });

  h.test('subtitles force_style from a preset style is exact', () {
    final result = buildSubtitlesFilter(
      filename: 'captions.srt',
      style: captionPresetById('clean-box')!.style,
      fontsDir: '/fonts',
    );
    h.expectEq(
      result.filter,
      'subtitles=filename=captions.srt:fontsdir=/fonts:'
      "force_style='FontName=Noto Sans,FontSize=40,"
      'PrimaryColour=&H00FFFFFF,BackColour=&H4C000000,'
      "Bold=0,Italic=0,Alignment=2,MarginV=48,MarginL=32,MarginR=32'",
    );
    h.expectEq(result.warnings.length, 0);
  });

  h.test('subtitles alignment mapping and sanitised family warning', () {
    final topLeft = buildSubtitlesFilter(
      filename: 'a.srt',
      style: CaptionStyle(
        alignment: TextAlignment.left,
        verticalPosition: CaptionVerticalPosition.top,
        font: FontRef(family: "Bad, Font'Name", weight: 800),
        stroke: TextStroke(widthPx: 5),
        lineSpacingPx: 6,
      ),
    );
    h.expectTrue(topLeft.filter.contains('Alignment=7'));
    h.expectTrue(topLeft.filter.contains('Bold=-1'));
    h.expectTrue(topLeft.filter.contains('Outline=5'));
    h.expectTrue(topLeft.filter.contains('FontName=Bad  FontName'));
    h.expectEq(topLeft.warnings.length, 2);
    h.expectTrue(topLeft.warnings[0].contains('sanitised'));
    h.expectTrue(topLeft.warnings[1].contains('line spacing'));
  });
}
