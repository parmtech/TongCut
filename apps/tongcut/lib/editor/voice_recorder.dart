import 'dart:io';

import 'package:flutter/services.dart';

/// Voiceover recording (N4e).
///
/// Real microphone capture on every platform build (audio
/// slice 3 completed desktop): Android (MediaRecorder,
/// RECORD_AUDIO requested only when the user taps Record), iOS
/// and macOS (AVAudioRecorder, mic usage description in
/// Info.plist / audio-input entitlement on macOS), Windows
/// (waveIn/WASAPI-era WinMM capture in the runner, WAV) and
/// Linux (ALSA capture via libasound in the runner, WAV), all
/// over the `au.parmtech.tongcut/voice_recorder` channel. The
/// native side records into app-private/temp storage and returns
/// the file path; the controller probes it and places it on the
/// audio track at the playhead as a `voice` clip, so ducking and
/// every other audio tool apply to it like any clip.
///
/// Honest refusal where capture genuinely cannot run (no
/// microphone, permission denied, missing ALSA library):
/// [UnsupportedVoiceRecorder] / native errors carry the reason
/// and the import-a-voice-file alternative instead of pretending
/// to record. Real-microphone proof on Windows/Linux hardware:
/// NOT RUN (device layer). No AI: plain microphone capture.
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

/// Recorder over the native channel on all five platforms.
/// Native implementations: MainActivity.kt (Android),
/// IosMediaBridge.swift (iOS), MainFlutterWindow.swift (macOS),
/// voice_recorder_windows.cpp (Windows waveIn -> WAV),
/// voice_recorder_linux.cc (Linux ALSA -> WAV). Contract:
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
      : Platform.isWindows
      ? 'Windows microphone (waveIn)'
      : Platform.isLinux
      ? 'Linux microphone (ALSA)'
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

/// Builds/environments without a wired recorder (tests, unknown
/// platforms): refuses honestly with the working alternative.
class UnsupportedVoiceRecorder implements VoiceRecorder {
  UnsupportedVoiceRecorder([String? platformName])
    : _platformName = platformName ?? Platform.operatingSystem;

  final String _platformName;

  @override
  bool get isSupported => false;

  @override
  String get label => 'not available on $_platformName yet';

  String get _reason =>
      'Voiceover recording is not available in this '
      '$_platformName build, so TongCut will not pretend to '
      'record. Import a voice file with the Import button and '
      'add it from the media bin instead.';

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
  if (Platform.isAndroid ||
      Platform.isIOS ||
      Platform.isMacOS ||
      Platform.isWindows ||
      Platform.isLinux) {
    return MethodChannelVoiceRecorder();
  }
  return UnsupportedVoiceRecorder();
}
