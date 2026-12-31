import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:tongcut/design/theme.dart';
import 'package:tongcut/editor/editor_controller.dart';
import 'package:tongcut/editor/media_gateway.dart';
import 'package:tongcut/editor/native_media_bridge.dart';
import 'package:tongcut/screens/media_picker_screen.dart';
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';

class _Gateway extends MediaGateway {
  _Gateway({this.fail = false});
  bool fail;
  @override
  Future<String> probeJson(String path) async {
    if (fail) {
      throw MediaGatewayException(
        'ffprobe could not read "$path".',
        'libavformat.so not found',
      );
    }
    return jsonEncode({
      'streams': [
        {
          'index': 0, 'codec_name': 'h264', 'codec_type': 'video',
          'width': 1080, 'height': 1920, 'r_frame_rate': '30/1',
          'avg_frame_rate': '30/1', 'duration': '6.0',
        },
        {'index': 1, 'codec_name': 'aac', 'codec_type': 'audio'},
      ],
      'format': {'format_name': 'mov,mp4', 'duration': '6.0', 'size': '10'},
    });
  }
  @override
  Future<Uint8List?> extractFrame(String path,
          {required Duration at, int maxWidth = 480}) async =>
      null;
  @override
  Future<String> generateSampleClip(String outputPath,
      {Duration duration = const Duration(seconds: 6),
      int width = 320, int height = 240, int fps = 30}) async =>
      outputPath;
  @override
  Future<EncoderProbeResult> probeEncoders() async =>
      const EncoderProbeResult(
          encoders: {EncoderKind.h264, EncoderKind.aac},
          hardwareAccelerated: false,
          source: 'fake');
  @override
  Future<String> pickH264Encoder() async => 'h264_mediacodec';
  @override
  ExportRun runExport(List<String> args,
          {required Duration totalDuration,
          void Function(double progress)? onProgress}) =>
      ExportRun(Future.value(0), () {});
}

class _Bridge implements NativeMediaBridge {
  _Bridge(this.picked);
  List<String> picked;
  @override
  Future<List<String>> pickMedia({required bool gallery}) async => picked;
  @override
  Future<String> publishExport(String p, String n) async => 'content://x/$n';
  @override
  Future<String> publishPhoto(String p, String n) async => 'content://x/$n';
  @override
  Future<String> importsDir() async => Directory.systemTemp.path;
  @override
  Future<String> exportsDir() async => Directory.systemTemp.path;
  @override
  Future<String> appFilesDir() async => Directory.systemTemp.path;
  @override
  Future<String> appSupportDir() async => Directory.systemTemp.path;
  @override
  Future<String> draftsDir() async => Directory.systemTemp.path;
}

core.Project _draftWithClip() {
  final now = DateTime.utc(2026, 12, 31);
  return core.Project(
    id: 'project-1',
    name: 'Draft',
    canvas: core.CanvasSettings.vertical9x16(),
    timeline: core.Timeline(tracks: [
      core.Track(id: 'track-video', type: core.TrackType.video, name: 'Video',
          clips: [
            core.Clip(
                id: 'clip-1',
                start: Duration.zero,
                duration: const Duration(seconds: 6),
                mediaId: 'media-1',
                label: 'first.mp4'),
          ]),
      core.Track(id: 'track-text', type: core.TrackType.text, name: 'Text'),
      core.Track(id: 'track-audio', type: core.TrackType.audio, name: 'Audio'),
    ]),
    mediaAssets: [
      core.MediaAsset(
          id: 'media-1',
          uri: '/data/imports/first.mp4',
          kind: core.MediaKind.video,
          mode: core.MediaReferenceMode.copied,
          duration: const Duration(seconds: 6),
          width: 1080,
          height: 1920,
          displayName: 'first.mp4'),
    ],
    createdAt: now,
    modifiedAt: now,
  );
}

void main() {
  test('reopened draft import does not collide media/clip ids', () async {
    final controller = EditorController(
      gateway: _Gateway(),
      nativeBridge: _Bridge(['/picked/second.mp4']),
      project: _draftWithClip(),
    );
    addTearDown(controller.dispose);
    final ok = await controller.importFile('/picked/second.mp4',
        sourceAlreadyCopied: true);
    expect(ok, isTrue, reason: controller.status);
    expect(controller.project.mediaAssets, hasLength(2));
    expect(controller.videoTrack!.clips, hasLength(2));
    final ids = controller.videoTrack!.clips.map((c) => c.id).toSet();
    expect(ids, hasLength(2));
    expect(controller.project.mediaById('media-1')!.uri,
        '/data/imports/first.mp4');
  });

  testWidgets('picker import failure stays open with reason', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final controller = EditorController(
      gateway: _Gateway(fail: true),
      nativeBridge: _Bridge(['/picked/bad.mp4']),
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(MaterialApp(
      theme: tongCutTheme(),
      home: MediaPickerScreen(controller: controller),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('picker-gallery')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('picker-add')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('media-picker')), findsOneWidget);
    expect(find.byKey(const Key('picker-notice')), findsOneWidget);
    expect(find.textContaining('libavformat.so not found'), findsWidgets);
  });
}
