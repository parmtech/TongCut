import 'package:flutter_test/flutter_test.dart';
import 'package:tongcut/editor/effect_library.dart';
import 'package:tongcut/screens/editor_screen.dart';
import 'package:tongcut_render/tongcut_render.dart';

/// Slice H: library stacks preview in the shader where
/// feasible (temporal/oversized/multi-spatial stay on the
/// labelled graph still), shaped-transition outgoing terms,
/// and fadegrays channel-average desaturation.
void main() {
  group('library shader mapping', () {
    test('28 of 41 presets are shader-carried, temporal are not', () {
      expect(effectLibrary.length, 41);
      final carried = effectLibrary.where(libraryPresetShaderCarried).toList();
      expect(carried.length, 28);
      for (final preset in effectLibrary) {
        if (preset.temporal) {
          expect(
            libraryPresetShaderCarried(preset),
            isFalse,
            reason: '${preset.id} is temporal',
          );
        }
      }
    });

    test('carried stack resolves to shader ops with aspect/soft params', () {
      final ops = libraryPreviewOpsForStack(const [
        AppliedLibraryEffect(id: 'photo-sepia', strength: 0.7),
        AppliedLibraryEffect(id: 'body-spotlight', strength: 0.5),
      ], aspect: 4 / 3);
      expect(ops, isNotNull);
      expect(ops!.length, 2);
      expect(ops[0].kind, LibraryPreviewOpKind.sepia);
      expect(ops[1].kind, LibraryPreviewOpKind.spotlight);
      expect(ops[1].param, closeTo(4 / 3, 1e-9));

      final soft = libraryPreviewOpsForStack(const [
        AppliedLibraryEffect(id: 'photo-soft-glow'),
      ]);
      expect(soft!.single.kind, LibraryPreviewOpKind.dreamGlow);
      expect(soft.single.param, 1);
    });

    test('temporal, oversized and multi-spatial stacks route to still', () {
      expect(
        libraryPreviewOpsForStack(const [
          AppliedLibraryEffect(id: 'video-trail'),
        ]),
        isNull,
      );
      expect(
        libraryPreviewOpsForStack([
          for (var i = 0; i < 5; i++)
            const AppliedLibraryEffect(id: 'photo-sepia'),
        ]),
        isNull,
      );
      expect(
        libraryPreviewOpsForStack(const [
          AppliedLibraryEffect(id: 'video-pixelate'),
          AppliedLibraryEffect(id: 'video-sketch'),
        ]),
        isNull,
      );
      expect(libraryPreviewOpsForStack(const []), isEmpty);
    });
  });

  group('shaped transition preview terms', () {
    test('fadegrays matrix desaturates toward channel average', () {
      final m = averageDesaturationMatrix(0);
      // Red (255,0,0) -> average grey 85 on every channel.
      expect(m[0] * 255, closeTo(85, 1e-9));
      expect(m[5] * 255, closeTo(85, 1e-9));
      expect(m[10] * 255, closeTo(85, 1e-9));
      final identity = averageDesaturationMatrix(1);
      expect(identity[0], 1);
      expect(identity[1], 0);
    });

    test('transition primitives resolve for shaped kinds', () {
      expect(
        transitionPrimitiveFor(
          kind: 'fade',
          direction: 'left',
          fadeThrough: 'black',
        ),
        'fadeblack',
      );
      expect(
        transitionPrimitiveFor(
          kind: 'slide',
          direction: 'left',
          xfadeOverride: 'squeezeh',
        ),
        'squeezeh',
      );
    });
  });
}
