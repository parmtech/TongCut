import 'dart:convert';
import 'dart:io';

import 'package:tongcut_beauty/tongcut_beauty.dart';

import '../beauty/face_landmarker_service.dart';

/// MediaPipe metrics-capture probe (slice C).
///
/// CI launches the built binary with
/// `TONGCUT_BEAUTY_METRICS_PROBE=1` while capturing the process's
/// network connections (tools/windows_metrics_capture.ps1 on
/// Windows; strace record for Linux in
/// docs/BEAUTY_METRICS_CAPTURE.md). The probe runs the real
/// on-device detector once on a synthetic fixture frame — which
/// is exactly when the MediaPipe runtime would try to send usage
/// metrics — then writes a JSON marker and exits. The capture
/// script asserts no non-loopback connection was made (desktop
/// dead-proxy block) AND that detection actually ran
/// (`unavailableReason == null`), so a broken detector cannot
/// pass as "blocked". Unset in normal launches.
Future<int> runBeautyMetricsProbe() async {
  final markerPath = Platform.environment['TONGCUT_E2E_MARKER_FILE'];
  var faces = -1;
  String? unavailable;
  var bodyReshapeApplied = false;
  double? segmentationConfidence;
  var segmentationIou = 0.0;
  try {
    final frame = syntheticFaceImage(width: 320, height: 320);
    final detection = await sharedBeautyDetector.detect(frame);
    faces = detection.faces.length;
    unavailable = detection.unavailableReason;
    // Slice I: exercise the classic segmentation + body
    // reshape path inside the capture window too (pure
    // Dart, no model/network types; the marker proves it
    // ran, the capture proves nothing left the process).
    final bodyFrame = syntheticMovingSubjectFrame(t: 0.5);
    final cx = syntheticSubjectCentreX(0.5);
    final reshape = applyBodyReshape(
      bodyFrame,
      BeautySettings(strengths: const {BeautyParameter.bodySlim: 60}),
      faceBox: (left: cx - 0.055, top: 0.115, right: cx + 0.055, bottom: 0.285),
      backgroundFrames: [
        syntheticMovingSubjectFrame(t: 0),
        syntheticMovingSubjectFrame(t: 1),
      ],
      previousFrame: syntheticMovingSubjectFrame(t: 0.38),
    );
    bodyReshapeApplied = reshape.applied;
    segmentationConfidence = reshape.mask?.confidence;
    if (reshape.mask != null) {
      segmentationIou = bodyMaskIou(
        reshape.mask!,
        syntheticSubjectGroundTruth(t: 0.5),
      );
    }
    // Give any metrics client a chance to attempt its connection
    // while the capture is watching; blocked attempts hit the
    // dead loopback proxy and fail fast.
    await Future<void>.delayed(const Duration(seconds: 3));
    await sharedBeautyDetector.dispose();
  } on Object catch (e) {
    unavailable = '$e';
  }
  final ok = unavailable == null && bodyReshapeApplied;
  final payload = jsonEncode({
    'ok': ok,
    'probe': 'beauty-metrics',
    'faces': faces,
    'unavailableReason': unavailable,
    'bodyReshapeApplied': bodyReshapeApplied,
    'segmentationConfidence': segmentationConfidence,
    'segmentationIou': double.parse(segmentationIou.toStringAsFixed(3)),
    'platform': Platform.operatingSystem,
  });
  stdout.writeln('TONGCUT_BEAUTY_METRICS_PROBE $payload');
  await stdout.flush();
  if (markerPath != null && markerPath.isNotEmpty) {
    try {
      final marker = File(markerPath);
      await marker.parent.create(recursive: true);
      await marker.writeAsString('$payload\n', flush: true);
    } on Object {
      // Missing marker fails the capture step honestly.
    }
  }
  return ok ? 0 : 1;
}
