/// Plain test runner (no package:test offline). Exit code non-zero on
/// any failure. Run: dart test/run_tests.dart
library;

import 'dart:io';

import 'package:tongcut_beauty/tongcut_beauty.dart';

int _passed = 0;
int _failed = 0;

void check(String name, bool condition) {
  if (condition) {
    _passed++;
  } else {
    _failed++;
    stdout.writeln('FAIL: $name');
  }
}

void checkThrows(String name, void Function() body) {
  var threw = false;
  try {
    body();
  } catch (_) {
    threw = true;
  }
  check(name, threw);
}

bool close(double a, double b, [double eps = 1e-9]) => (a - b).abs() <= eps;

FaceLandmarkSet syntheticFace() {
  // Deterministic 468 points on a grid inside the unit square.
  final points = <LandmarkPoint>[
    for (var i = 0; i < faceLandmarkCount; i++)
      LandmarkPoint(0.2 + 0.6 * (i % 24) / 23, 0.15 + 0.7 * (i ~/ 24) / 19),
  ];
  return FaceLandmarkSet(points: points, confidence: 0.92, trackingId: 7);
}

void main() {
  // --- Beauty parameters ---------------------------------------------
  check('identity is identity', BeautySettings.identity.isIdentity);
  check(
      'all categories populated',
      BeautyCategory.values
          .every((c) => BeautyParameter.inCategory(c).isNotEmpty));
  const requiredParams = <String>[
    'skinSmooth',
    'teethWhitening',
    'eyeBrightening',
    'blemishRemoval',
    'darkCircleReduction',
    'faceSlim',
    'jawReshape',
    'cheekReshape',
    'foreheadReshape',
    'chinReshape',
    'noseReshape',
    'lipReshape',
    'eyeReshape',
    'bodySlim',
    'lipstick',
    'blush',
    'eyeshadow',
    'brows',
    'lashes',
    'contactLenses',
    'hairColour',
    'portraitLight',
  ];
  check('required parameters exist',
      requiredParams.every((k) => BeautyParameter.fromKey(k) != null));
  final s = BeautySettings.identity
      .withStrength(BeautyParameter.skinSmooth, 60)
      .withStrength(BeautyParameter.lipstick, 80);
  check('strength stored', s.strengthOf(BeautyParameter.skinSmooth) == 60);
  check('normalised', close(s.normalised(BeautyParameter.lipstick), 0.8));
  check('active list', s.activeParameters.length == 2);
  check(
      'zero removes',
      s
              .withStrength(BeautyParameter.lipstick, 0)
              .strengthOf(BeautyParameter.lipstick) ==
          0);
  checkThrows('strength >100 rejected',
      () => s.withStrength(BeautyParameter.skinSmooth, 101));
  checkThrows('strength <0 rejected',
      () => BeautySettings(strengths: const {BeautyParameter.blush: -1}));
  final coloured =
      s.withColour(BeautyColourSlot.lipstick, RgbaColor.fromHex('#B03060'));
  check('colour hex roundtrip',
      coloured.colourOf(BeautyColourSlot.lipstick)!.hex == '#B03060');
  check(
      'json roundtrip', BeautySettings.fromJson(coloured.toJson()) == coloured);
  final withUnknown = BeautySettings.fromJson(<String, Object?>{
    'strengths': <String, Object?>{'skinSmooth': 10, 'futureParam': 50},
  });
  check(
      'unknown json keys ignored',
      withUnknown.strengthOf(BeautyParameter.skinSmooth) == 10 &&
          withUnknown.activeParameters.length == 1);
  final halfway = BeautySettings.identity.lerp(
      BeautySettings(strengths: const {BeautyParameter.skinSmooth: 100}), 0.5);
  check('lerp midpoint', halfway.strengthOf(BeautyParameter.skinSmooth) == 50);
  checkThrows('lerp t range', () => s.lerp(s, 1.5));

  // --- Presets ---------------------------------------------------------
  check('presets present', beautyPresets.length >= 5);
  check('preset ids unique',
      beautyPresets.map((p) => p.id).toSet().length == beautyPresets.length);
  check('original preset is identity',
      beautyPresetById('original')!.settings.isIdentity);
  check(
      'non-original presets do something',
      beautyPresets
          .where((p) => p.id != 'original')
          .every((p) => !p.settings.isIdentity));
  check('unknown preset null', beautyPresetById('nope') == null);

  // --- Landmarks -------------------------------------------------------
  final face = syntheticFace();
  check('468 points', face.points.length == 468);
  checkThrows(
      'wrong point count rejected',
      () => FaceLandmarkSet(
          points: const [LandmarkPoint(0.5, 0.5)], confidence: 0.5));
  checkThrows('bad confidence rejected',
      () => FaceLandmarkSet(points: face.points, confidence: 1.2));
  checkThrows(
      'non-finite rejected',
      () => FaceLandmarkSet(points: <LandmarkPoint>[
            const LandmarkPoint(double.nan, 0),
            ...face.points.skip(1),
          ], confidence: 0.5));
  final box = face.boundingBox;
  check('bounding box sane',
      close(box.left, 0.2) && close(box.right, 0.8) && box.width > 0);
  const unconfigured = LandmarkTopology.unconfigured();
  check('unconfigured topology flagged', !unconfigured.isConfigured);
  checkThrows('unconfigured anchor throws',
      () => face.anchor(FaceAnchor.noseTip, unconfigured));
  final topology = LandmarkTopology(
    regions: const {
      FaceRegion.leftEye: [10, 11, 12],
      FaceRegion.rightEye: [20, 21, 22],
    },
    anchors: const {
      FaceAnchor.leftEyeCentre: 11,
      FaceAnchor.rightEyeCentre: 21,
      FaceAnchor.noseTip: 100,
    },
  );
  check('configured topology', topology.isConfigured);
  check('region points',
      face.regionPoints(FaceRegion.leftEye, topology).length == 3);
  check('centroid inside box',
      box.contains(face.centroidOf(FaceRegion.leftEye, topology)));
  check('inter-eye distance positive', face.interEyeDistance(topology) > 0);
  checkThrows(
      'topology index range',
      () => LandmarkTopology(regions: const {
            FaceRegion.nose: [468]
          }, anchors: const {}));
  check(
      'model requirement is permissive + on-device',
      landmarkModelRequirement.licenceMustBePermissive &&
          landmarkModelRequirement.weightsRedistributionAllowed &&
          landmarkModelRequirement.runsFullyOnDevice &&
          landmarkModelRequirement.pointCount == 468);

  // --- Shader uniforms ---------------------------------------------------
  final uniforms = buildBeautyUniforms(coloured, face: face);
  final byName = <String, ShaderUniform>{for (final u in uniforms) u.name: u};
  check(
      'uniform per parameter',
      BeautyParameter.values
          .every((p) => byName.containsKey(strengthUniformName(p))));
  check('uniform normalised value',
      close(byName['uSkinSmooth']!.values.single, 0.6));
  check(
      'colour uniform vec4',
      byName['uLipstickColour']!.values.length == 4 &&
          close(byName['uLipstickColour']!.values[3], 1.0));
  check('face present uniform', byName['uFacePresent']!.values.single == 1);
  final noFace = buildBeautyUniforms(coloured);
  check('no-face uniform',
      noFace.firstWhere((u) => u.name == 'uFacePresent').values.single == 0);
  checkThrows(
      'mix range', () => buildBeautyUniforms(coloured, beforeAfterMix: 2));
  final layout = uniformBlockLayout(uniforms);
  check('layout covers all', layout.entries.length == uniforms.length);
  check('layout total 16-aligned', layout.totalBytes % 16 == 0);
  check('layout offsets increasing', () {
    for (var i = 1; i < layout.entries.length; i++) {
      if (layout.entries[i].offsetBytes < layout.entries[i - 1].offsetBytes) {
        return false;
      }
    }
    return true;
  }());
  check(
      'vec4 aligned to 16',
      layout.entries
          .where((e) => e.kind == UniformKind.vec4)
          .every((e) => e.offsetBytes % 16 == 0));
  check('identity only composite pass',
      activePasses(BeautySettings.identity).length == 1);
  check(
      'makeup pass active',
      activePasses(coloured).contains(BeautyPass.makeup) &&
          activePasses(coloured).contains(BeautyPass.skin));
  check('landmark texture spec',
      landmarkTextureSpec.width == 468 && landmarkTextureSpec.height == 1);

  // --- Before/after ------------------------------------------------------
  const ba = BeforeAfterState();
  check('default edited mix 1', ba.mix == 1.0);
  check('hold original mix 0', ba.holdOriginal().mix == 0.0);
  check('release back', ba.holdOriginal().releaseHold().mix == 1.0);
  check(
      'split mode',
      ba.withSplit(0.25).mode == BeforeAfterMode.split &&
          ba.withSplit(0.25).splitPosition == 0.25);
  checkThrows('split range', () => ba.withSplit(1.2));

  // --- Privacy -----------------------------------------------------------
  check('privacy on-device only', beautyPrivacyGuarantee.isOnDeviceOnly);
  check(
      'privacy no network/telemetry',
      !beautyPrivacyGuarantee.networkAllowed &&
          !beautyPrivacyGuarantee.telemetryAllowed);
  // Structural scan: lib/ must contain no network types. privacy.dart is
  // excluded because it lists the forbidden fragments as data.
  final libDir = Directory('lib');
  var scanned = 0;
  var clean = true;
  for (final entity in libDir.listSync(recursive: true)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      if (entity.path.endsWith('privacy.dart')) continue;
      scanned++;
      final source = entity.readAsStringSync();
      for (final fragment in forbiddenNetworkFragments) {
        if (source.contains(fragment)) {
          clean = false;
          stdout.writeln('NETWORK FRAGMENT $fragment in ${entity.path}');
        }
      }
      // Only dart:core (implicit) and dart:math imports allowed.
      for (final line in source.split('\n')) {
        final trimmed = line.trim();
        // Relative imports are fine; flag package:/other dart: imports.
        if (trimmed.startsWith('import ') &&
            (trimmed.contains('package:') ||
                (trimmed.contains('dart:') &&
                    !trimmed.contains('dart:math')))) {
          clean = false;
          stdout.writeln('FORBIDDEN IMPORT $trimmed in ${entity.path}');
        }
      }
    }
  }
  check('lib scanned', scanned >= 7);
  check('lib has no network types/imports', clean);

  // --- Templates ---------------------------------------------------------
  final template = TemplateProject.fromProject(
    id: 'tpl-1',
    name: 'Birthday Reel',
    canvasWidth: 1080,
    canvasHeight: 1920,
    clips: const [
      ProjectClipSnapshot(
          id: 'clip-a', kind: SlotKind.video, startMs: 0, durationMs: 3000),
      ProjectClipSnapshot(
          id: 'clip-b', kind: SlotKind.video, startMs: 3000, durationMs: 2000),
      ProjectClipSnapshot(
          id: 'title',
          kind: SlotKind.text,
          startMs: 0,
          durationMs: 5000,
          isUserMedia: false,
          text: 'Happy Birthday'),
      ProjectClipSnapshot(
          id: 'music',
          kind: SlotKind.audio,
          startMs: 0,
          durationMs: 5000,
          isUserMedia: false,
          assetId: 'track-1'),
    ],
    licences: const [
      AssetLicence(
        assetId: 'track-1',
        licenceName: 'CC-BY-4.0',
        source: 'Example Library',
        commercialUseAllowed: true,
        redistributionAllowed: true,
        attribution: 'Music by Example',
      ),
    ],
    beauty: beautyPresetById('bare-glow')!.settings,
  );
  check('user media became slots', template.slots.length == 3);
  check('template duration', template.durationMs == 5000);
  check(
      'text slot default',
      template.slots.firstWhere((s) => s.id == 'title').defaultText ==
          'Happy Birthday');
  check('publishable with licence', template.isPublishable(['track-1']));
  check('missing licence blocks',
      !template.isPublishable(['track-1', 'sticker-9']));
  check('attribution surfaced',
      template.requiredAttributions.single == 'Music by Example');
  final badLicence = TemplateProject(
    id: 'tpl-2',
    name: 'Bad',
    canvasWidth: 1080,
    canvasHeight: 1080,
    slots: template.slots,
    licences: const [
      AssetLicence(
        assetId: 'track-1',
        licenceName: 'CC-BY-NC-4.0',
        source: 'Somewhere',
        commercialUseAllowed: false,
        redistributionAllowed: true,
      ),
    ],
  );
  check('non-commercial licence blocks publish',
      badLicence.publishProblems(['track-1']).isNotEmpty);
  final filled = template.instantiate(
    {'clip-a': 'media://a', 'clip-b': 'media://b', 'title': 'Hi'},
    candidateDurationsMs: {'clip-a': 4000, 'clip-b': 2000},
  );
  check('instantiate ok', filled.problems.isEmpty && filled.filled.length == 3);
  final unfilled = template.instantiate({'clip-a': 'media://a'});
  check('unfilled required reported', unfilled.problems.length == 2);
  final tooShort = template.instantiate(
    {'clip-a': 'media://a', 'clip-b': 'media://b', 'title': 'Hi'},
    candidateDurationsMs: {'clip-a': 1000},
  );
  check('too-short candidate reported', tooShort.problems.isNotEmpty);
  check('unknown slot reported',
      template.instantiate({'nope': 'x'}).problems.isNotEmpty);
  final templateJson = TemplateProject.fromJson(template.toJson());
  check(
      'template json roundtrip',
      templateJson.slots.length == template.slots.length &&
          templateJson.licences.single == template.licences.single &&
          templateJson.beauty == template.beauty);
  checkThrows(
      'duplicate slot id rejected',
      () => TemplateProject(
            id: 'x',
            name: 'x',
            canvasWidth: 1,
            canvasHeight: 1,
            slots: [template.slots.first, template.slots.first],
            licences: const [],
          ));

  // --- Photo mode --------------------------------------------------------
  final crop916 = cropForAspect(
      imageWidth: 4000, imageHeight: 3000, aspect: PhotoAspect.story916);
  check('9:16 crop inside', crop916.isInsideUnitSquare);
  check('9:16 crop ratio',
      close((crop916.width * 4000) / (crop916.height * 3000), 9 / 16, 1e-6));
  check(
      'original crop full',
      cropForAspect(
              imageWidth: 100,
              imageHeight: 100,
              aspect: PhotoAspect.original) ==
          NormRect.full);
  final focused = cropForAspect(
      imageWidth: 4000,
      imageHeight: 3000,
      aspect: PhotoAspect.square,
      focusX: 0.0);
  check('focus clamped to edge', close(focused.left, 0));
  final session = PhotoEditSession(
    imageRef: 'photo-1',
    imageWidth: 4000,
    imageHeight: 3000,
    filter: PhotoFilterChoice(filterId: 'matte-lemon', strength: 70),
    beauty: beautyPresetById('matte-lemon-fresh')!.settings,
    texts: const [
      PhotoTextOverlay(
          id: 't1', text: 'Hello', bounds: NormRect(0.1, 0.8, 0.8, 0.1)),
    ],
    stickers: const [
      PhotoSticker(
          id: 's1',
          assetId: 'lemon-star',
          bounds: NormRect(0.8, 0.05, 0.15, 0.15)),
    ],
  ).withAspect(PhotoAspect.portrait45);
  check('session crop applied', session.crop.isInsideUnitSquare);
  check('output size positive',
      session.outputPixelSize.width > 0 && session.outputPixelSize.height > 0);
  final rotated = PhotoEditSession(
      imageRef: 'p',
      imageWidth: 4000,
      imageHeight: 3000,
      rotationQuarterTurns: 5);
  check('quarter turns normalised', rotated.normalisedQuarterTurns == 1);
  check(
      'rotated output swapped',
      rotated.outputPixelSize.width == 3000 &&
          rotated.outputPixelSize.height == 4000);
  final sessionJson = PhotoEditSession.fromJson(session.toJson());
  check(
      'session json roundtrip',
      sessionJson.beauty == session.beauty &&
          sessionJson.filter == session.filter &&
          sessionJson.texts.single.text == 'Hello' &&
          sessionJson.stickers.single.assetId == 'lemon-star' &&
          sessionJson.crop == session.crop);
  checkThrows(
      'bad crop rejected',
      () => PhotoEditSession(
          imageRef: 'p',
          imageWidth: 10,
          imageHeight: 10,
          crop: const NormRect(0.5, 0.5, 0.6, 0.6)));

  // --- Collage math --------------------------------------------------------
  for (var n = 1; n <= 9; n++) {
    for (final style in CollageStyle.values) {
      final cells =
          collageLayout(count: n, style: style, gap: 0.02, padding: 0.01);
      check('collage n=$n $style count', cells.length == n);
      check('collage n=$n $style inside',
          cells.every((c) => c.isInsideUnitSquare));
      var overlaps = false;
      for (var i = 0; i < cells.length; i++) {
        for (var j = i + 1; j < cells.length; j++) {
          final a = cells[i];
          final b = cells[j];
          final overlapX = a.left < b.right - 1e-9 && b.left < a.right - 1e-9;
          final overlapY = a.top < b.bottom - 1e-9 && b.top < a.bottom - 1e-9;
          if (overlapX && overlapY) overlaps = true;
        }
      }
      check('collage n=$n $style no overlap', !overlaps);
    }
  }
  final grid4 = collageLayout(count: 4, gap: 0, padding: 0);
  check('grid4 tiles canvas',
      close(grid4.fold<double>(0, (sum, c) => sum + c.area), 1.0));
  final hero = collageLayout(count: 3, style: CollageStyle.heroLeft, gap: 0);
  check('hero larger than side', hero.first.area > hero[1].area);
  checkThrows('collage count range', () => collageLayout(count: 10));
  checkThrows('collage gap range', () => collageLayout(count: 2, gap: 0.5));

  stdout.writeln('passed=$_passed failed=$_failed');
  if (_failed > 0) exitCode = 1;
}
