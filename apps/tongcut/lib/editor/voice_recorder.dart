import 'dart:io';

import 'package:flutter/services.dart';

/// Voiceover recording (N4e).
///
/// Real microphone capture where the platform build carries it:
/// Android (MediaRecorder, RECORD_AUDIO requested only when the
/// user taps Record), iOS and macOS (AVAudioRecorder, mic usage
/// description in Info.plist / audio-input entitlement on macOS)
/// over the `au.parmtech.tongcut/voice_recorder` channel. The
/// native side records AAC .m4a into app-private storage and
/// returns the file path; the controller probes it and places it
/// on the audio track at the playhead as a `voice` clip, so
/// ducking and every other audio tool apply to it like any clip.
///
/// Honest refusal elsewhere: Linux/Windows desktop builds have no
/// recorder wired yet, so [UnsupportedVoiceRecorder] throws with
/// the reason and the import-a-voice-file alternative instead of
/// pretending to record. No AI: this is plain microphone capture.
class VoiceRecording {
  const VoiceRecording({required this.path, this.duration});
  final String path;
  final Duration? duration;
}

class VoiceRecorderException implements Exception {
  VoiceRecorderException(this.message);
  final String message;
  @override
  String toString() => message;
}

abstract class VoiceRecorder {
  /// True when this build can actually capture from a microphone.
  bool get isSupported;

  /// Human-readable recorder name for status reporting.
  String get label;

  /// Starts capturing. Throws [VoiceRecorderException] with a
  /// user-readable reason (unsupported platform, mic permission
  /// denied, no microphone) — never silently "records" nothing.
  Future<void> start();

  /// Stops and returns the recorded file.
  Future<VoiceRecording> stop();

  /// Stops and discards. Safe when not recording.
  Future<void> cancel();
}

/// Android/iOS/macOS recorder over the native channel. Native
/// implementations: MainActivity.kt (Android), IosMediaBridge.swift
/// (iOS), MainFlutterWindow.swift (macOS). Contract:
/// start -> null, stop -> {path, durationMs}, cancel -> null;
/// errors carry a user-readable message.
class MethodChannelVoiceRecorder implements VoiceRecorder {
  MethodChannelVoiceRecorder([MethodChannel? channel])
    : _channel = channel ?? const MethodChannel(channelName);

  static const String channelName = 'au.parmtech.tongcut/voice_recorder';
  final MethodChannel _channel;

  @override
  bool get isSupported => true;

  @override
  String get label => Platform.isAndroid
      ? 'Android microphone (MediaRecorder)'
      : Platform.isIOS
      ? 'iPhone/iPad microphone (AVAudioRecorder)'
      : 'Mac microphone (AVAudioRecorder)';

  Future<T?> _call<T>(String method) async {
    try {
      return await _channel.invokeMethod<T>(method);
    } on PlatformException catch (e) {
      throw VoiceRecorderException(
        e.message ?? 'Voiceover recording failed (${e.code}).',
      );
    } on MissingPluginException {
      throw VoiceRecorderException(
        'Voiceover recording is not available in this build. '
        'Import a voice file instead.',
      );
    }
  }

  @override
  Future<void> start() => _call<void>('start');

  @override
  Future<VoiceRecording> stop() async {
    final result = await _call<Map<Object?, Object?>>('stop');
    final path = result?['path'];
    if (path is! String || path.isEmpty) {
      throw VoiceRecorderException(
        'Voiceover recording produced no file; nothing was added.',
      );
    }
    final durationMs = result?['durationMs'];
    return VoiceRecording(
      path: path,
      duration: durationMs is num
          ? Duration(milliseconds: durationMs.round())
          : null,
    );
  }

  @override
  Future<void> cancel() async {
    try {
      await _call<void>('cancel');
    } on VoiceRecorderException {
      // Cancelling a recorder that never started is not an error.
    }
  }
}

/// Desktop builds without a wired recorder (Linux/Windows today):
/// refuses honestly with the working alternative.
class UnsupportedVoiceRecorder implements VoiceRecorder {
  UnsupportedVoiceRecorder([String? platformName])
    : _platformName = platformName ?? Platform.operatingSystem;

  final String _platformName;

  @override
  bool get isSupported => false;

  @override
  String get label => 'not available on $_platformName yet';

  String get _reason =>
      'Voiceover recording is not wired on $_platformName desktop '
      'yet, so TongCut will not pretend to record. Record on '
      'Android, iPhone/iPad or Mac, or import a voice file with '
      'the Import button and add it from the media bin.';

  @override
  Future<void> start() async => throw VoiceRecorderException(_reason);

  @override
  Future<VoiceRecording> stop() async => throw VoiceRecorderException(_reason);

  @override
  Future<void> cancel() async {}
}

VoiceRecorder defaultVoiceRecorder() {
  if (Platform.environment['FLUTTER_TEST'] == 'true') {
    // Tests inject a fake; the default must never open a real mic.
    return UnsupportedVoiceRecorder('test environment');
  }
  if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
    return MethodChannelVoiceRecorder();
  }
  return UnsupportedVoiceRecorder();
}
