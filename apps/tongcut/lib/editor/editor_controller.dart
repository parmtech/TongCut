import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:tongcut_beauty/tongcut_beauty.dart' as beauty;
import 'package:tongcut_colour/tongcut_colour.dart' as colour;
import 'package:tongcut_core/tongcut_core.dart' as core;
import 'package:tongcut_export/tongcut_export.dart';
import 'package:tongcut_media/tongcut_media.dart' as media;
import 'package:tongcut_motion/tongcut_motion.dart' as motion;
import 'package:tongcut_render/tongcut_render.dart';
import 'package:tongcut_text/tongcut_text.dart' as text;
import 'package:tongcut_track/tongcut_track.dart' as track;

import 'adjustment_layer.dart';
import 'animated_sticker.dart';
import 'android_media.dart';
import 'audio_depth2.dart';
import 'audio_fx.dart';
import 'caption_io.dart';
import 'colour_grade.dart';
import 'effect_library.dart';
import 'effect_plugin.dart';
import 'media_depth.dart';
import 'layer_animation.dart';
import 'ios_media.dart';
import 'native_media_bridge.dart';
import 'voice_recorder.dart';
import 'export_background.dart';
import 'export_queue_store.dart';
import 'export_planner.dart';
import 'font_pack.dart';
import 'media_gateway.dart';
import 'svg_sticker.dart';
import 'text_overlay_raster.dart';
import 'motion_edit.dart';
import 'motion_tracking.dart';
import 'beat_detection.dart';
import 'music_library.dart';
import 'sfx_library.dart';
import 'music_loop.dart';
import 'text_animation.dart';
import 'template_slots.dart';
import 'text_decoration.dart';
import 'track_effects.dart';
import '../beauty/beauty_export_prerender.dart';
import '../beauty/body_cutout_prerender.dart';
import '../beauty/beauty_preview.dart' show uiImageToRgba;
import '../beauty/face_landmarker_service.dart';
import '../preview/frame_source.dart';
import '../preview/still_cache.dart';
import '../preview/proxy_media.dart';
import '../preview/preview_audio.dart';

/// Editor state + operations for the I1 end-to-end flow:
/// import → timeline edit → preview → export.
///
/// Owns the core [core.EditorSession] (undo/redo), the probed media
/// bin (tongcut_media), the preview descriptor (tongcut_render, same
/// graph as export) and the export queue (tongcut_export). All media
/// execution goes through [MediaGateway] so widget tests can fake
/// FFmpeg while integration tests run the real thing.
///
/// On Android (J2) the default gateway is the bundled-FFmpeg
/// [AndroidMediaGateway]; on iOS (K1) it is the in-process bundled
/// [IosMediaGateway] (VideoToolbox encode). [nativeBridge] provides
/// the system picker/gallery import plus gallery/Photos export
/// publishing on both. Desktop keeps the system-FFmpeg gateway and
/// path import until its bundled build lands.
class EditorController extends ChangeNotifier {
  EditorController({
    MediaGateway? gateway,
    NativeMediaBridge? nativeBridge,
    // Back-compat alias (J2 name); prefer [nativeBridge].
    NativeMediaBridge? androidBridge,
    core.Project? project,
    DateTime Function()? clock,
    PreviewAudioPlayer? previewAudioPlayer,
    VoiceRecorder? voiceRecorder,
    DecoderTextureSession? decoderTextureSession,
    PreviewPlatform? previewPlatform,
    this.proxyCacheDir,
    this.injectedProxyManager,
    this.waveformCacheDir,
    this.mediaLibraryDir,
    this.importModeDefault = core.MediaReferenceMode.linked,
    ExportBackgroundKeeper? exportBackgroundKeeper,
    this.beautyDetector,
    this.exportQueueStore,
  }) : exportBackgroundKeeper =
           exportBackgroundKeeper ?? PlatformExportBackgroundKeeper(),
       decoderTextureSession =
           decoderTextureSession ?? MethodChannelDecoderTextureSession(),
       previewPlatform = previewPlatform ?? currentPreviewPlatform(),
       previewAudioPlayer = previewAudioPlayer ?? defaultPreviewAudioPlayer(),
       voiceRecorder = voiceRecorder ?? defaultVoiceRecorder(),
       gateway =
           gateway ??
           (Platform.isAndroid
               ? AndroidMediaGateway()
               : Platform.isIOS
               ? IosMediaGateway()
               : ProcessMediaGateway()),
       nativeBridge =
           nativeBridge ??
           androidBridge ??
           (Platform.isAndroid
               ? AndroidNativeBridge()
               : Platform.isIOS
               ? IosNativeBridge()
               : null),
       _clock = clock ?? DateTime.now,
       _session = core.EditorSession(project ?? _newProject(clock)) {
    _refreshPreview();
    _restorePersistedExports();
  }

  /// Persisted export-queue manifest (slice B), provided by
  /// the shell beside the drafts. Null in tests / bare editor:
  /// the queue then lives in memory only, as before.
  final ExportQueueStore? exportQueueStore;

  String? _exportQueueRestoreError;

  /// Honest restore problem (corrupt manifest, unrestorable
  /// entries), surfaced in the queue panel/status. Null when
  /// the persisted queue restored cleanly (or none existed).
  String? get exportQueueRestoreError => _exportQueueRestoreError;

  /// Restores persisted jobs (see export_queue_store.dart for
  /// semantics). Queued jobs auto-resume; held/interrupted
  /// jobs wait for an explicit resume. Runs synchronously in
  /// the constructor like draft loading, so the first frame
  /// already shows the real queue.
  void _restorePersistedExports() {
    final store = exportQueueStore;
    if (store == null) return;
    final result = store.load();
    _exportQueueRestoreError = result.error;
    var restoredQueued = 0;
    var restoredHeld = 0;
    for (final entry in result.entries) {
      try {
        exportQueue.enqueue(entry.job);
      } on ArgumentError catch (e) {
        _exportQueueRestoreError =
            '${_exportQueueRestoreError ?? ''} '
            'Queued export ${entry.job.id} was not restored: '
            '${e.message}';
        continue;
      }
      _queuedExports[entry.job.id] = _QueuedExport(
        job: entry.job,
        project: entry.project,
        bin: entry.bin,
        coverAt: entry.coverAt,
        interrupted: entry.interrupted,
      );
      // A partial from a dead encoder must never be promoted
      // or mistaken for output; resume re-encodes from zero.
      if (entry.interrupted) {
        unawaited(_deleteQuietly(entry.job.tempOutputPath));
      }
      if (entry.job.state == ExportJobState.queued) restoredQueued++;
      if (entry.job.state == ExportJobState.paused) restoredHeld++;
      // Job ids must not collide with restored ones.
      final suffix = int.tryParse(entry.job.id.split('-').last);
      if (suffix != null && suffix > _jobCounter) _jobCounter = suffix;
    }
    if (result.entries.isNotEmpty) {
      _setStatus(
        'Export queue restored: $restoredQueued queued'
        '${restoredHeld > 0 ? ', $restoredHeld held/paused (resume from the export queue)' : ''}'
        '${_exportQueueRestoreError != null ? '. $_exportQueueRestoreError' : ''}',
      );
    } else if (_exportQueueRestoreError != null) {
      _setStatus(_exportQueueRestoreError!);
    }
    if (restoredQueued > 0) {
      unawaited(exportBackgroundKeeper.start('Exporting video'));
      unawaited(_pumpExportQueue());
    }
    // Persist the normalised state (running->held etc.) so a
    // second crash does not re-report the same interruption.
    _persistExportQueue();
  }

  /// Writes the current non-terminal queue to the manifest.
  /// Called on every queue mutation; progress persists at
  /// coarse steps only (see _runQueuedExport) to bound IO.
  /// A write failure is surfaced once in status and never
  /// fails the export itself.
  void _persistExportQueue() {
    final store = exportQueueStore;
    if (store == null) return;
    try {
      store.save([
        for (final job in exportQueue.jobs)
          if (!job.isTerminal && _queuedExports[job.id] != null)
            PersistedExport(
              job: job,
              project: _queuedExports[job.id]!.project,
              bin: _queuedExports[job.id]!.bin,
              coverAt: _queuedExports[job.id]!.coverAt,
              interrupted: _queuedExports[job.id]!.interrupted,
            ),
      ]);
    } on Object catch (e) {
      _exportQueueRestoreError =
          'Export queue could not be saved for restart: $e';
    }
  }

  /// True when [jobId] resume re-encodes from the start
  /// (checkpoint pause / interrupted by restart), so the
  /// panel labels it instead of implying continuation.
  bool exportJobRestartsOnResume(String jobId) =>
      _queuedExports[jobId]?.interrupted ?? false;

  /// Pause mechanism label for the queue panel.
  String get exportPauseModeLabel => switch (gateway.exportPauseMode) {
    ExportPauseMode.suspendProcess =>
      'Pause suspends the encoder; resume continues it.',
    ExportPauseMode.suspendThreads =>
      'Pause suspends the encoder threads; resume continues it.',
    ExportPauseMode.checkpointRestart =>
      'Pause stops the encode and holds the job; resume '
          're-encodes from the start (iOS encoder runs in-process).',
    ExportPauseMode.unsupported =>
      'Running export cannot be paused on this platform; '
          'queued jobs can be held.',
  };

  final MediaGateway gateway;

  /// Keeps the export queue alive when the app is backgrounded
  /// (Android foreground service / iOS grace assertion / desktop
  /// no-op); injected in tests. See export_background.dart.
  final ExportBackgroundKeeper exportBackgroundKeeper;

  /// Plays the rendered preview-audio mix (M1); injected in tests.
  final PreviewAudioPlayer previewAudioPlayer;

  /// Microphone capture for voiceover (N4e); injected in tests.
  /// Unsupported platforms carry an honest-refusal recorder.
  final VoiceRecorder voiceRecorder;

  /// Platform decoder-texture session (Android identity-graph
  /// preview; see lib/preview/frame_source.dart). Injected in tests.
  final DecoderTextureSession decoderTextureSession;

  /// Platform frame-source selection runs for; injected in tests.
  final PreviewPlatform previewPlatform;

  /// Proxy cache directory provided by the shell, if any.
  final Directory? proxyCacheDir;

  /// Injected proxy manager (tests), if any.
  final ProxyManager? injectedProxyManager;

  /// Waveform peaks cache directory provided by the shell, if any.
  final Directory? waveformCacheDir;

  /// Where copy-mode imports are stored (`<dir>/<projectId>/…`).
  /// The shell passes the app media library beside drafts; null
  /// falls back to the native imports dir / temp (labelled in
  /// the import status, never silent).
  final Directory? mediaLibraryDir;

  /// Remembered import choice (Settings); the import dialog
  /// overrides per import.
  core.MediaReferenceMode importModeDefault;

  /// Media ids verified missing by a restore/health pass
  /// (legacy assets without recorded identity).
  final Set<String> _verifiedMissingIds = {};
  ProxyManager? _proxyManager;

  /// Generated-proxy manager (proxy slice). Cache lives in
  /// [proxyCacheDir] when the shell provides it
  /// (`<drafts-parent>/cache/proxies`, inside Settings cache-clear
  /// scope), else the temp `tongcut-proxy-cache` (also in scope).
  ProxyManager get proxyManager => _proxyManager ??=
      injectedProxyManager ??
      ProxyManager(
        gateway: gateway,
        cacheDir:
            proxyCacheDir ??
            Directory('${Directory.systemTemp.path}/tongcut-proxy-cache'),
        onChanged: _onProxyChanged,
      );

  Set<String> _readyProxyPaths = {};

  void _onProxyChanged() {
    if (_disposed) return;
    notifyListeners();
    // Only a change in the ready set changes which file preview
    // reads; progress ticks must not re-extract preview frames.
    final ready = {
      for (final entry in proxyManager.entries.values)
        if (entry.isReady) entry.proxyPath!,
    };
    if (ready.length != _readyProxyPaths.length ||
        !ready.containsAll(_readyProxyPaths)) {
      _readyProxyPaths = ready;
      _refreshPreview();
    }
  }

  /// Honest one-line proxy status for the editor, or null.
  String? get proxyStatusLine => _proxyManager?.statusLine;

  /// True while any proxy is generating.
  bool get proxyGenerating => _proxyManager?.generatingEntry != null;

  /// Generation progress 0..1 for the active proxy, if any.
  double? get proxyProgress => _proxyManager?.generatingEntry?.progress;

  /// Completes when background proxy generation settles (tests).
  Future<void> get proxyIdle => _proxyManager?.idle ?? Future<void>.value();

  /// Cancels in-flight proxy generation (partial files deleted;
  /// preview keeps using the originals).
  void cancelProxyGeneration() => _proxyManager?.cancelAll();

  /// Starts background proxy generation for [asset] when the
  /// toggle is on and the source is large enough to earn one.
  void _maybeGenerateProxy(media.ProbedMediaAsset asset) {
    if (!_proxyEditingEnabled || !proxyEligible(asset)) return;
    unawaited(proxyManager.ensureProxy(asset));
  }

  // --- Audio-depth-2 waveforms --------------------------------------
  //
  // Peaks generate in the background through the same gateway
  // (bundled FFmpeg) and cache by sampled-content hash; the
  // timeline paints ready peaks and labels generating/failed
  // honestly. Generation never blocks editing or export.
  WaveformStore? _waveformStore;

  WaveformStore get waveformStore => _waveformStore ??= WaveformStore(
    cacheDir:
        waveformCacheDir ??
        Directory('${Directory.systemTemp.path}/tongcut-waveform-cache'),
    runFfmpeg: (args) =>
        gateway.runExport(args, totalDuration: Duration.zero).done,
    onChanged: () {
      if (!_disposed) notifyListeners();
    },
  );

  /// Starts waveform generation for every bin asset with audio
  /// that a timeline clip uses (idempotent; cached peaks return
  /// immediately). Called on import/place and by the editor shell
  /// when a draft opens.
  void ensureWaveformsForTimeline() {
    final usedMedia = {
      for (final track in timeline.tracks)
        for (final clip in track.clips)
          if (clip.mediaId != null) clip.mediaId!,
    };
    for (final asset in _bin.values) {
      if (!asset.probe.hasAudio || !usedMedia.contains(asset.id)) continue;
      unawaited(waveformStore.ensure(asset.id, asset.uri));
    }
  }

  void _ensureWaveform(media.ProbedMediaAsset asset) {
    if (!asset.probe.hasAudio) return;
    unawaited(waveformStore.ensure(asset.id, asset.uri));
  }

  /// Sliced ready peaks per clip id for the timeline painter
  /// (source window + reverse honoured; freeze = no peaks).
  Map<String, WaveformPeaks> get waveformPeaksByClipId {
    final out = <String, WaveformPeaks>{};
    for (final track in timeline.tracks) {
      for (final clip in track.clips) {
        if (clip.mediaId == null || clip.freezeFrame) continue;
        final entry = waveformStore.entryFor(clip.mediaId!);
        if (entry == null || !entry.isReady) continue;
        final sliced = entry.peaks!.sliceForClip(
          sourceIn: clip.sourceIn,
          sourceDuration: clip.sourceDuration,
          reversed: clip.reversed,
        );
        if (!sliced.isEmpty) out[clip.id] = sliced;
      }
    }
    return out;
  }

  /// Honest generating/failed label per clip id for the timeline.
  Map<String, String> get waveformStatusByClipId {
    final out = <String, String>{};
    for (final track in timeline.tracks) {
      for (final clip in track.clips) {
        if (clip.mediaId == null || clip.freezeFrame) continue;
        final asset = _bin[clip.mediaId];
        if (asset == null || !asset.probe.hasAudio) continue;
        final entry = waveformStore.entryFor(clip.mediaId!);
        if (entry == null || entry.status == WaveformStatus.generating) {
          out[clip.id] = 'waveform generating…';
        } else if (entry.status == WaveformStatus.failed) {
          out[clip.id] = 'waveform unavailable';
        }
      }
    }
    return out;
  }

  bool _recordingVoiceover = false;

  /// True between a successful record start and stop/cancel.
  bool get recordingVoiceover => _recordingVoiceover;

  /// Picker/gallery bridge (Android MediaStore, iOS Photos), null
  /// on desktop.
  final NativeMediaBridge? nativeBridge;

  /// Face detector for beauty preview/export (slice 18); null
  /// uses the shared MediaPipe detector. Injectable for tests.
  final BeautyLandmarkDetector? beautyDetector;

  /// Back-compat alias for [nativeBridge] (J2 name).
  NativeMediaBridge? get androidBridge => nativeBridge;

  /// True when the system picker/gallery import is available.
  bool get canPickMedia => nativeBridge != null;

  /// True when finished exports are published to the gallery.
  bool get canPublishToGallery => nativeBridge != null;
  final DateTime Function() _clock;
  final core.EditorSession _session;
  final ExportQueue exportQueue = ExportQueue();

  final Map<String, media.ProbedMediaAsset> _bin = {};
  int _mediaCounter = 0;
  int _clipCounter = 0;

  /// Mints a media id that cannot collide with a reopened draft's
  /// existing assets or bin entries (counters restart per session,
  /// so a plain ++counter re-mints media-1 on reopen and corrupts
  /// the bin / throws on clip add).
  String _mintMediaId() {
    String id;
    do {
      id = 'media-${++_mediaCounter}';
    } while (_bin.containsKey(id) || project.mediaById(id) != null);
    return id;
  }

  String _mintClipId() {
    String id;
    do {
      id = 'clip-${++_clipCounter}';
    } while (timeline.clipById(id) != null);
    return id;
  }

  int _jobCounter = 0;

  Duration _playhead = Duration.zero;
  String? _selectedClipId;
  bool _playing = false;
  Timer? _playTimer;

  // M1 preview audio: rendered mix synced to the playhead.
  PreviewAudioState _previewAudioState = PreviewAudioState.idle;
  String _previewAudioStatus = 'Preview audio idle.';
  int _previewAudioGeneration = 0;
  ExportRun? _previewAudioRender;
  Object? _previewAudioTimeline;
  Timer? _previewAudioRestartTimer;
  int _previewAudioEditTicks = 0;
  String? _previewAudioFile;
  bool _busy = false;

  // N4c: caption style preset applied to new manual/imported
  // captions; applying a preset also restyles existing clips.
  String _captionStylePresetId = defaultCaptionStylePresetId;
  String _status = 'Import media or add a sample clip to start editing.';
  List<String> _warnings = const [];

  Uint8List? _previewFrame;
  ui.Image? _previewImage;
  // N4a: CPU still-frame preview inputs for advanced colour grades.
  RgbaImage? _previewCpuFrame;
  colour.CubeLut? _previewLut;
  // Slice 9: parsed LUTs by path (clip + adjustment grades)
  // for the baked shader grade, and the decoded canvas
  // background image for the shader background sampler.
  Map<String, colour.CubeLut> _previewLuts = const {};
  ui.Image? _previewBackgroundImage;
  RenderGraph? _previewGraph;
  PreviewDescriptor? _previewDescriptor;
  String? _previewClipId;
  Uint8List? _previewTransitionFrame;
  int _previewGeneration = 0;

  /// Recently extracted preview stills (slice A): grade-slider
  /// edits and playhead revisits reuse the identical source /
  /// graph still instead of re-running FFmpeg. Still-based
  /// preview stays labelled; this only removes redundant
  /// extraction (see preview/still_cache.dart).
  final PreviewStillCache previewStillCache = PreviewStillCache();

  Future<Uint8List?> _extractRawStill(String path, Duration at) async {
    final key = PreviewStillCache.rawKey(path, at);
    final cached = previewStillCache.get(key);
    if (cached != null) return cached;
    final frame = await gateway.extractFrame(path, at: at);
    previewStillCache.put(key, frame);
    return frame;
  }

  int? _previewTextureId;
  String? _previewTexturePath;
  PreviewFrameSourceDecision? _previewFrameSource;

  bool _disposed = false;
  ExportJob? _activeJob;
  String? _lastExportedFilePath;
  ExportRun? _activeRun;

  // Export-completion queue runner state: per-job snapshot +
  // completion, the job currently encoding (incl. suspended),
  // and the sequential pump guard.
  final Map<String, _QueuedExport> _queuedExports = {};
  _QueuedExport? _activeExport;
  var _exportPumpRunning = false;
  var _lastKeeperPercent = -1;
  CapabilityReport? _capability;
  EncoderProbeResult? _encoderProbe;

  static core.Project _newProject(DateTime Function()? clock) {
    final now = (clock ?? DateTime.now)().toUtc();
    return core.Project(
      id: 'project-${now.microsecondsSinceEpoch}',
      name: 'Untitled project',
      canvas: core.CanvasSettings.vertical9x16(),
      timeline: core.Timeline(
        tracks: [
          core.Track(
            id: 'track-video',
            type: core.TrackType.video,
            name: 'Video',
          ),
          core.Track(id: 'track-text', type: core.TrackType.text, name: 'Text'),
          core.Track(
            id: 'track-audio',
            type: core.TrackType.audio,
            name: 'Audio',
          ),
        ],
      ),
      createdAt: now,
      modifiedAt: now,
    );
  }

  core.Project get project => _session.project;
  core.Timeline get timeline => project.timeline;
  Duration get playhead => _playhead;
  String? get selectedClipId => _selectedClipId;
  bool get playing => _playing;

  /// Preview-audio state + honest status line for the editor UI.
  PreviewAudioState get previewAudioState => _previewAudioState;
  String get previewAudioStatus => _previewAudioStatus;
  bool get busy => _busy;
  String get status => _status;
  List<String> get warnings => _warnings;
  bool get canUndo => _session.canUndo;
  bool get canRedo => _session.canRedo;
  List<media.ProbedMediaAsset> get mediaBin => List.unmodifiable(_bin.values);
  Map<String, media.ProbedMediaAsset> get binById => Map.unmodifiable(_bin);
  Uint8List? get previewFrame => _previewFrame;

  /// Decoded preview frame for the I2 GPU shader widget.
  ui.Image? get previewImage => _previewImage;

  /// The exact render graph export compiles for the preview clip.
  RenderGraph? get previewGraph => _previewGraph;

  /// Base-clip mask/chroma + active range effect at the playhead,
  /// from the identical stored state export compiles, for the
  /// shader preview program (previewShaderEffectsAt).
  ShaderPreviewEffects get previewShaderEffects =>
      previewShaderEffectsAt(project, _playhead);

  /// Preview frame pixels for the CPU reference (advanced colour
  /// grade still preview, N4a).
  RgbaImage? get previewCpuFrame => _previewCpuFrame;

  /// Parsed LUT for the preview clip's grade, when it has one and
  /// the installed file could be read.
  colour.CubeLut? get previewLut => _previewLut;

  /// Parsed LUTs by path for the baked shader grade.
  Map<String, colour.CubeLut> get previewLuts => _previewLuts;

  /// Decoded canvas background image, when the canvas
  /// background is an image and the file could be read.
  ui.Image? get previewBackgroundImage => _previewBackgroundImage;

  /// Whole-frame post pass (range/adjustment over the
  /// composited stage incl. overlay/text, as export) runs when
  /// the backend supports shader image filters (Impeller) and
  /// a post effect is active. Otherwise the post group applies
  /// over the base frame only, labelled in the stage.
  bool get previewWholeFramePost {
    if (!ui.ImageFilter.isShaderFilterSupported) return false;
    final effects = previewShaderEffects;
    return effects.rangeBlurSigma > 0 ||
        effects.rangePreset != null ||
        effects.rangeDenoise ||
        effects.rangeLibraryOps.isNotEmpty ||
        effects.adjustmentLayers.isNotEmpty;
  }

  /// Whole-frame post program for the stage, when
  /// [previewWholeFramePost] and the graph resolves.
  WholeFramePreviewProgram? get previewWholeFrameProgram {
    final graph = _previewGraph;
    if (graph == null || !previewWholeFramePost) return null;
    try {
      return buildGpuPreviewProgram(
        graph,
        timeSeconds: previewLocalSeconds,
        effects: previewShaderEffects,
        lutsByPath: _previewLuts,
        backgroundImageWidth: _previewBackgroundImage?.width ?? 0,
        backgroundImageHeight: _previewBackgroundImage?.height ?? 0,
        wholeFramePost: true,
      ).wholeFrame;
    } on Object {
      return null;
    }
  }

  PreviewDescriptor? get previewDescriptor => _previewDescriptor;

  bool _proxyEditingEnabled = true;

  /// Settings proxy-editing toggle. On: preview descriptor
  /// compiles at half scale AND large/4K sources get a generated
  /// proxy file (bundled FFmpeg, hash-keyed cache) that preview
  /// reads once ready. Off: full-canvas preview from the
  /// originals, in-flight generation cancelled. Export always
  /// uses the original media either way.
  bool get proxyEditingEnabled => _proxyEditingEnabled;
  set proxyEditingEnabled(bool value) {
    if (value == _proxyEditingEnabled) return;
    _proxyEditingEnabled = value;
    if (value) {
      for (final asset in _bin.values) {
        _maybeGenerateProxy(asset);
      }
    } else {
      _proxyManager?.cancelAll();
    }
    _refreshPreview();
  }

  double get previewProxyScale => _proxyEditingEnabled ? 0.5 : 1.0;

  /// Live decoder-texture id when selection chose the platform
  /// decoder texture (Android, identity graph), else null.
  int? get previewTextureId => _previewTextureId;

  /// Frame-source decision + stated reason for the current preview
  /// (decoder texture vs FFmpeg-still shader fallback).
  PreviewFrameSourceDecision? get previewFrameSource => _previewFrameSource;
  ExportJob? get activeJob => _activeJob;

  /// Path of the most recent completed export file on this device
  /// (the share sheet shares exactly this file; null until an
  /// export completes — a partial/running export is never
  /// shareable).
  String? get lastExportedFilePath => _lastExportedFilePath;
  CapabilityReport? get capability => _capability;

  core.Clip? get selectedClip =>
      _selectedClipId == null ? null : timeline.clipById(_selectedClipId!);

  /// First video track (the one import appends to and export reads).
  core.Track? get videoTrack {
    for (final track in timeline.tracks) {
      if (track.type == core.TrackType.video) return track;
    }
    return null;
  }

  /// Video clip under the playhead, if any.
  core.Clip? get clipAtPlayhead => videoTrack?.clipAt(_playhead);

  // --- import ---------------------------------------------------------

  /// Probes, validates and imports [path], appending a clip for it to
  /// the video track (audio media goes to the audio track). Returns
  /// true on success; on failure [status] explains honestly and the
  /// project is untouched.
  Future<bool> importFile(
    String path, {
    core.MediaReferenceMode? mode,

    /// True when [path] is already an app-private copy (system
    /// picker, generated sample): recorded as copied without
    /// copying again, whatever [mode] asked — the picker gives
    /// TongCut a copy and no original path to link.
    bool sourceAlreadyCopied = false,

    /// Mobile linked import (slice B): [path] is the usable
    /// path now (resolved original / staged working copy),
    /// [linkUri] is the durable original reference recorded
    /// as the asset uri, [linkBookmark] the iOS bookmark.
    String? linkUri,
    String? linkBookmark,
    String? displayName,
  }) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      _setStatus('Enter a media file path to import.');
      return false;
    }
    _busy = true;
    notifyListeners();
    try {
      final json = await gateway.probeJson(trimmed);
      final id = _mintMediaId();
      final asset = media.FfprobeParser.parseAsset(
        json,
        id: id,
        uri: trimmed,
        importedAt: _clock().toUtc(),
      );
      final validation = media.ImportValidator.validate(
        trimmed,
        probe: asset.probe,
      );
      if (!validation.isAccepted) {
        _setStatus(
          'Import rejected: '
          '${validation.issues.where((i) => i.isError).map((i) => i.message).join(' ')}',
        );
        return false;
      }
      final effectiveMode = linkUri != null
          ? core.MediaReferenceMode.linked
          : sourceAlreadyCopied
          ? core.MediaReferenceMode.copied
          : (mode ?? importModeDefault);
      var binAsset = asset;
      String? originalUri;
      if (effectiveMode == core.MediaReferenceMode.copied &&
          !sourceAlreadyCopied) {
        final libraryDir =
            mediaLibraryDir ??
            Directory(
              nativeBridge != null
                  ? await nativeBridge!.importsDir()
                  : '${Directory.systemTemp.path}/tongcut-imported-media',
            );
        final copyPath = await copyMediaIntoProject(
          sourcePath: trimmed,
          libraryDir: libraryDir,
          projectId: project.id,
          mediaId: id,
        );
        originalUri = trimmed;
        binAsset = asset.copyWith(uri: copyPath);
      }
      final observed = await observeMediaFile(binAsset.uri);
      final coreAsset = core.MediaAsset(
        id: binAsset.id,
        // Linked mobile media: the project references the
        // original (content:// URI / bookmarked file), while
        // the bin holds the usable path for probe/export.
        uri: linkUri ?? binAsset.uri,
        kind: core.MediaKind.values.byName(binAsset.kind.name),
        mode: effectiveMode,
        duration: binAsset.duration,
        width: binAsset.probe.displayWidth,
        height: binAsset.probe.displayHeight,
        displayName: displayName ?? binAsset.displayName,
        originalUri: originalUri ?? linkUri,
        linkBookmark: linkBookmark,
        fileSizeBytes: observed.fileSizeBytes,
        fileModifiedAt: observed.fileModifiedAt,
        contentHash: observed.contentHash,
      );
      _bin[id] = binAsset;
      _maybeGenerateProxy(binAsset);
      _ensureWaveform(binAsset);
      _warnings = [
        for (final issue in validation.issues)
          if (!issue.isError) issue.message,
      ];
      _appendClipFor(binAsset, coreAsset: coreAsset);
      _setStatus(
        'Imported ${binAsset.displayName} '
        '(${binAsset.kind.name}, ${_formatDuration(binAsset.duration)}, '
        '${effectiveMode == core.MediaReferenceMode.copied ? 'copied into project storage' : 'linked to the original file — moving or deleting it will need a relink'}) '
        'and added it to the timeline.',
      );
      return true;
    } on media.ProbeException catch (e) {
      _setStatus('Import failed: ${e.message}');
      return false;
    } on MediaGatewayException catch (e) {
      _setStatus(
        'Import failed: ${e.message}'
        '${e.detail == null || e.detail!.isEmpty ? '' : ' ${e.detail}'}',
      );
      return false;
    } on ArgumentError catch (e) {
      _setStatus('Import failed: $e');
      return false;
    } on FileSystemException catch (e) {
      _setStatus(
        'Import failed: ${e.message} (${e.path}). '
        'Nothing was imported; copy-mode import never silently '
        'falls back to linking.',
      );
      return false;
    } finally {
      _busy = false;
      notifyListeners();
      _refreshPreview();
    }
  }

  /// Imports media chosen in the gallery/Photos picker ([gallery] true)
  /// or system file picker. The native side copies the picked
  /// content into app-private storage first, so each returned path
  /// goes through the exact same probe/validate/import path as a
  /// typed path. Returns how many files were imported (0 = the user
  /// cancelled, or every pick was rejected — [status] says which).
  Future<int> importFromPicker({
    required bool gallery,
    core.MediaReferenceMode? mode,
  }) async {
    final bridge = nativeBridge;
    if (bridge == null) {
      _setStatus(
        'The system picker is not available on this platform; '
        'enter a media file path instead.',
      );
      notifyListeners();
      return 0;
    }
    final List<PickedMedia> picked;
    try {
      picked = await bridge.pickMediaDetailed(
        gallery: gallery,
        mode: mode ?? importModeDefault,
      );
    } on Exception catch (e) {
      _setStatus('Import failed: $e');
      notifyListeners();
      return 0;
    }
    if (picked.isEmpty) {
      _setStatus('Import cancelled.');
      notifyListeners();
      return 0;
    }
    var imported = 0;
    for (final item in picked) {
      if (await importPickedMedia(item)) imported++;
    }
    if (picked.length > 1) {
      _setStatus(
        'Imported $imported of ${picked.length} picked file(s) '
        'to the timeline.',
      );
      notifyListeners();
    }
    return imported;
  }

  /// Imports one picker item honouring its link/copy outcome.
  Future<bool> importPickedMedia(PickedMedia item) {
    if (item.isLinked && item.linkUri != null) {
      return importFile(
        item.path,
        mode: core.MediaReferenceMode.linked,
        linkUri: item.linkUri,
        linkBookmark: item.linkBookmark,
        displayName: item.displayName,
      );
    }
    return importFile(item.path, sourceAlreadyCopied: true);
  }

  /// Detailed picker for the media-picker grid (link/copy
  /// choice staged with the selection).
  Future<List<PickedMedia>> pickMediaDetailed({
    required bool gallery,
    core.MediaReferenceMode? mode,
  }) async {
    final bridge = nativeBridge;
    if (bridge == null) {
      _setStatus(
        'The system picker is not available on this platform; '
        'enter a media file path instead.',
      );
      notifyListeners();
      return const [];
    }
    try {
      return await bridge.pickMediaDetailed(
        gallery: gallery,
        mode: mode ?? importModeDefault,
      );
    } on Exception catch (e) {
      _setStatus('Import failed: $e');
      notifyListeners();
      return const [];
    }
  }

  /// Opens the system picker (slice 19 picker-first flow) and
  /// returns the app-private copies WITHOUT importing them, so the
  /// media-picker grid can stage, order and confirm the selection
  /// before anything lands on the timeline. Empty = cancelled or
  /// no picker on this platform ([status] says which).
  Future<List<String>> pickMediaPaths({required bool gallery}) async {
    final bridge = nativeBridge;
    if (bridge == null) {
      _setStatus(
        'The system picker is not available on this platform; '
        'enter a media file path instead.',
      );
      notifyListeners();
      return const [];
    }
    try {
      return await bridge.pickMedia(gallery: gallery);
    } on Exception catch (e) {
      _setStatus('Import failed: $e');
      notifyListeners();
      return const [];
    }
  }

  /// Imports already-picked app-private copies in exactly the
  /// order given (the picker grid's order badges), each through
  /// the same probe/validate path as [importFromPicker]. Returns
  /// how many landed; refusals stay in [status]/warnings.
  Future<int> importPickedPaths(List<String> paths) async {
    var imported = 0;
    for (final path in paths) {
      if (await importFile(path, sourceAlreadyCopied: true)) imported++;
    }
    if (paths.length > 1) {
      _setStatus(
        'Imported $imported of ${paths.length} picked file(s) '
        'to the timeline.',
      );
      notifyListeners();
    }
    return imported;
  }

  /// One thumbnail frame (PNG) for a picked/bin file, for the
  /// media-picker grid. Null when FFmpeg cannot read a frame —
  /// the grid then shows the kind icon, never a fake thumbnail.
  Future<Uint8List?> extractThumbnail(String path) =>
      gateway.extractFrame(path, at: Duration.zero, maxWidth: 240);

  /// Generates a synthetic sample clip with FFmpeg and imports it
  /// through the exact same path as a user file.
  Future<bool> addSampleClip({String? directory}) async {
    var dir = directory ?? Directory.systemTemp.path;
    if (directory == null && nativeBridge != null) {
      // App-private imports dir: writable by the bundled FFmpeg and
      // not subject to scoped-storage/Photos rules.
      try {
        dir = await nativeBridge!.importsDir();
        Directory(dir).createSync(recursive: true);
      } on Exception {
        // Fall back to the temp dir; generateSampleClip will report
        // honestly if that is not writable either.
      }
    }
    final path = '$dir/tongcut-sample-${_clock().microsecondsSinceEpoch}.mp4';
    _busy = true;
    notifyListeners();
    try {
      await gateway.generateSampleClip(path);
    } on MediaGatewayException catch (e) {
      _busy = false;
      _setStatus('Sample clip failed: ${e.message}');
      notifyListeners();
      return false;
    }
    _busy = false;
    return importFile(path, sourceAlreadyCopied: true);
  }

  void _appendClipFor(
    media.ProbedMediaAsset asset, {
    core.MediaAsset? coreAsset,
  }) {
    final isAudio = asset.kind == media.MediaKind.audio;
    final trackType = isAudio ? core.TrackType.audio : core.TrackType.video;
    var track = timeline.tracks.where((t) => t.type == trackType).firstOrNull;
    final duration = asset.duration ?? const Duration(seconds: 3);
    final clip = core.Clip(
      id: _mintClipId(),
      start: track == null || track.clips.isEmpty
          ? Duration.zero
          : track.clips.last.end,
      duration: duration,
      mediaId: asset.id,
      label: asset.displayName,
    );
    final resolvedCoreAsset =
        coreAsset ?? core.MediaAsset.fromJson(asset.toCoreMediaJson());
    _session.execute(
      core.TransformProjectCommand('Import ${asset.displayName}', (p) {
        var next = p.mediaById(asset.id) == null
            ? p.addMedia(resolvedCoreAsset)
            : p;
        var tl = next.timeline;
        track = tl.tracks.where((t) => t.type == trackType).firstOrNull;
        if (track == null) {
          final created = core.Track(
            id: 'track-${trackType.name}-imported',
            type: trackType,
            name: trackType.name,
          );
          tl = tl.addTrack(created);
          track = created;
        }
        // Recompute start against the live track inside the command.
        final start = track!.clips.isEmpty
            ? Duration.zero
            : track!.clips.last.end;
        tl = tl.addClip(
          track!.id,
          core.Clip(
            id: clip.id,
            start: start,
            duration: clip.duration,
            mediaId: clip.mediaId,
            label: clip.label,
          ),
        );
        return next.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _selectedClipId = clip.id;
  }

  /// Adds a bundled own-music loop (installed + verified by
  /// installBundledMusic) to the audio track at the playhead as a
  /// music-role clip. One undoable command; the clip records
  /// `bundledMusicId` so templates can re-install the loop from the
  /// bundle instead of carrying a device path. Re-adding the same
  /// loop reuses its bin asset.
  ///
  /// [loopToTimelineEnd] repeats the loop back to back until the
  /// timeline end (or the next audio clip, whichever comes first),
  /// the last repeat trimmed to land exactly there — real repeated
  /// clips, so preview audio and export mix them identically.
  /// [beatTrim] additionally snaps the covered end down to a whole
  /// number of beats at the track's BPM (or, without looping, snaps
  /// the single clip's duration to the nearest beat, never past
  /// the loop's own length). Grid maths from the recorded BPM —
  /// beat detection is the separate classic-DSP action in the Audio sheet.
  void addBundledMusic(
    BundledMusicTrack track,
    String installedPath, {
    bool loopToTimelineEnd = false,
    bool beatTrim = false,
  }) {
    final existing = _bin.values
        .where((a) => a.uri == installedPath)
        .firstOrNull;
    // Fresh id must not collide with media already in the project
    // (e.g. a reopened draft whose bin starts empty).
    var freshId = 'media-${++_mediaCounter}';
    while (_bin.containsKey(freshId) || project.mediaById(freshId) != null) {
      freshId = 'media-${++_mediaCounter}';
    }
    final asset =
        existing ??
        probedMusicAsset(
          track,
          id: freshId,
          path: installedPath,
          importedAt: _clock().toUtc(),
        );
    _bin[asset.id] = asset;
    _ensureWaveform(asset);
    final duration = track.duration;
    final audioTrack = timeline.tracks
        .where((t) => t.type == core.TrackType.audio)
        .firstOrNull;
    final placedStart = _placementStart(audioTrack, _playhead, duration);
    // Plan the segments against the current timeline: looping
    // covers up to the timeline end, stopping before the next
    // audio clip so repeats never overlap existing audio.
    final List<MusicLoopSegment> segments;
    var beatNote = '';
    if (loopToTimelineEnd) {
      var target = timeline.duration;
      for (final clip in audioTrack?.clips ?? const <core.Clip>[]) {
        if (clip.start > placedStart && clip.start < target) {
          target = clip.start;
        }
      }
      if (target <= placedStart) {
        segments = [
          MusicLoopSegment(index: 0, start: placedStart, duration: duration),
        ];
        beatNote =
            ' Nothing to loop over yet (the timeline ends at or '
            'before the playhead), so one loop was placed.';
      } else {
        try {
          final plan = planMusicLoop(
            start: placedStart,
            segmentDuration: duration,
            targetEnd: target,
            bpm: track.bpm,
            beatTrim: beatTrim,
          );
          segments = plan.segments;
          if (beatTrim) {
            beatNote = plan.beatTrimApplied
                ? ' End beat-trimmed to ${plan.beats} beats at '
                      '${track.bpm} BPM.'
                : ' Beat trim kept the exact end (less than one '
                      'beat to spare at ${track.bpm} BPM).';
          }
        } on ArgumentError catch (e) {
          _setStatus('Could not loop "${track.name}": ${e.message}');
          notifyListeners();
          return;
        }
      }
    } else if (beatTrim) {
      var snapped = snapDurationToBeatGrid(duration, track.bpm);
      if (snapped > duration) {
        // Never extend past the loop's own source length.
        snapped = snapDurationToBeatGrid(
          duration,
          track.bpm,
          mode: BeatSnap.floor,
        );
      }
      segments = [
        MusicLoopSegment(index: 0, start: placedStart, duration: snapped),
      ];
      beatNote =
          ' Beat-trimmed to ${wholeBeatsIn(snapped, track.bpm)} '
          'beats at ${track.bpm} BPM.';
    } else {
      segments = [
        MusicLoopSegment(index: 0, start: placedStart, duration: duration),
      ];
    }
    final clipIds = [
      for (var i = 0; i < segments.length; i++) 'clip-${++_clipCounter}',
    ];
    final coreAsset = core.MediaAsset.fromJson(asset.toCoreMediaJson());
    try {
      _session.execute(
        core.TransformProjectCommand('Add music ${track.name}', (p) {
          var next = p.mediaById(asset.id) == null ? p.addMedia(coreAsset) : p;
          var tl = next.timeline;
          var trackOnTimeline = tl.tracks
              .where((t) => t.type == core.TrackType.audio)
              .firstOrNull;
          if (trackOnTimeline == null) {
            trackOnTimeline = core.Track(
              id: 'track-audio',
              type: core.TrackType.audio,
              name: 'Audio',
            );
            tl = tl.addTrack(trackOnTimeline);
          }
          for (final segment in segments) {
            tl = tl.addClip(
              trackOnTimeline.id,
              core.Clip(
                id: clipIds[segment.index],
                start: segment.start,
                duration: segment.duration,
                mediaId: asset.id,
                label: track.name,
                properties: {
                  'bundledMusicId': track.id,
                  'audioRole': 'music',
                  'musicBpm': track.bpm,
                  'musicLicence': track.licence,
                  'musicSourceSeconds': track.seconds,
                  if (segments.length > 1) 'musicLoopIndex': segment.index,
                },
              ),
            );
          }
          return next.copyWith(timeline: tl).touched(_clock());
        }),
      );
    } on ArgumentError catch (e) {
      _setStatus('Could not add "${track.name}": ${e.message}');
      notifyListeners();
      return;
    }
    _selectedClipId = clipIds.first;
    final covered = segments.last.end - placedStart;
    _setStatus(
      segments.length > 1
          ? 'Added own music "${track.name}" (${track.bpm} BPM) '
                'looped ${segments.length}x from '
                '${_formatDuration(placedStart)} covering '
                '${_formatDuration(covered)} to the timeline end.'
                '$beatNote'
          : 'Added own music loop "${track.name}" '
                '(${track.bpm} BPM, '
                '${_formatDuration(segments.single.duration)}) at '
                '${_formatDuration(placedStart)}.$beatNote'
                '${loopToTimelineEnd ? '' : ' Turn on "Loop to end of timeline" to repeat it.'}',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Adds a bundled own sound effect (installed + verified by
  /// installBundledSfx) to the audio track at the playhead as an
  /// ordinary audio clip (audio slice 3). One undoable command;
  /// the clip records `bundledSfxId` + category + licence so the
  /// origin stays auditable in the project file. Preview mix and
  /// export read the same installed file (preview = export).
  /// Re-adding the same effect reuses its bin asset.
  void addBundledSfx(BundledSfx sfx, String installedPath) {
    final existing = _bin.values
        .where((a) => a.uri == installedPath)
        .firstOrNull;
    var freshId = 'media-${++_mediaCounter}';
    while (_bin.containsKey(freshId) || project.mediaById(freshId) != null) {
      freshId = 'media-${++_mediaCounter}';
    }
    final asset =
        existing ??
        probedSfxAsset(
          sfx,
          id: freshId,
          path: installedPath,
          importedAt: _clock().toUtc(),
        );
    _bin[asset.id] = asset;
    _ensureWaveform(asset);
    final audioTrack = timeline.tracks
        .where((t) => t.type == core.TrackType.audio)
        .firstOrNull;
    final placedStart = _placementStart(audioTrack, _playhead, sfx.duration);
    final clipId = 'clip-${++_clipCounter}';
    final coreAsset = core.MediaAsset.fromJson(asset.toCoreMediaJson());
    try {
      _session.execute(
        core.TransformProjectCommand('Add sound effect ${sfx.name}', (p) {
          var next = p.mediaById(asset.id) == null ? p.addMedia(coreAsset) : p;
          var tl = next.timeline;
          var trackOnTimeline = tl.tracks
              .where((t) => t.type == core.TrackType.audio)
              .firstOrNull;
          if (trackOnTimeline == null) {
            trackOnTimeline = core.Track(
              id: 'track-audio',
              type: core.TrackType.audio,
              name: 'Audio',
            );
            tl = tl.addTrack(trackOnTimeline);
          }
          tl = tl.addClip(
            trackOnTimeline.id,
            core.Clip(
              id: clipId,
              start: placedStart,
              duration: sfx.duration,
              mediaId: asset.id,
              label: sfx.name,
              properties: {
                'bundledSfxId': sfx.id,
                'sfxCategory': sfx.category,
                'sfxLicence': sfx.licence,
                'audioRole': 'sfx',
              },
            ),
          );
          return next.copyWith(timeline: tl).touched(_clock());
        }),
      );
    } on ArgumentError catch (e) {
      _setStatus('Could not add "${sfx.name}": ${e.message}');
      notifyListeners();
      return;
    }
    _selectedClipId = clipId;
    _setStatus(
      'Added own sound effect "${sfx.name}" (${sfx.category}, '
      '${sfx.seconds.toStringAsFixed(2)}s, ${sfx.licence}) at '
      '${_formatDuration(placedStart)} — undoable.',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// BPM recorded on [clip] (`musicBpm`), or null when none/usable.
  double? musicBpmOf(core.Clip clip) {
    final bpm = clip.properties['musicBpm'];
    return bpm is num && isUsableBpm(bpm) ? bpm.toDouble() : null;
  }

  /// Sets (or clears, with null) the BPM used for beat-grid trim
  /// on the selected clip — set by hand, or recorded by classic-
  /// DSP beat detection. Marking a BPM also marks the clip as
  /// music.
  void setSelectedMusicBpm(double? bpm) {
    final clip = selectedClip;
    if (clip == null) return;
    if (bpm != null && !isUsableBpm(bpm)) {
      _setStatus(
        'BPM must be between ${minMusicBpm.round()} and '
        '${maxMusicBpm.round()}; "${clip.label}" unchanged.',
      );
      notifyListeners();
      return;
    }
    updateClip(
      clip.id,
      properties: {'musicBpm': bpm, if (bpm != null) 'audioRole': 'music'},
      commandLabel: 'Set music BPM',
      status: bpm == null
          ? 'BPM cleared on "${clip.label}".'
          : '"${clip.label}" set to ${bpm.round()} BPM for '
                'beat-grid trim (grid anchored at the clip start).',
    );
  }

  /// Repeats the selected audio/music clip back to back until the
  /// timeline end (or the next clip on its track), last repeat
  /// trimmed to land exactly there; [beatTrim] snaps the covered
  /// end down to whole beats at the clip's recorded BPM. One
  /// undoable command. Repeats copy the clip's properties/volume
  /// but not its keyframe tracks (a trimmed repeat could not hold
  /// them); the original clip keeps everything.
  void loopSelectedMusicToTimelineEnd({bool beatTrim = false}) {
    final clip = selectedClip;
    final track = clip == null ? null : trackOfClip(clip.id);
    if (clip == null || track == null || track.type != core.TrackType.audio) {
      _setStatus('Select a music/audio clip first, then loop it.');
      notifyListeners();
      return;
    }
    var target = timeline.duration;
    for (final other in track.clips) {
      if (other.start > clip.start && other.start < target) {
        target = other.start;
      }
    }
    if (target <= clip.end && !beatTrim) {
      _setStatus(
        '"${clip.label}" already reaches '
        '${target <= clip.end ? 'the next clip / timeline end' : ''} '
        'at ${_formatDuration(clip.end)}; nothing to loop.',
      );
      notifyListeners();
      return;
    }
    final bpm = musicBpmOf(clip);
    if (beatTrim && bpm == null) {
      _setStatus(
        'Beat trim needs a BPM on "${clip.label}" — set one in '
        'the Audio sheet first, or run Detect beats there.',
      );
      notifyListeners();
      return;
    }
    final MusicLoopPlan plan;
    try {
      plan = planMusicLoop(
        start: clip.start,
        segmentDuration: clip.duration,
        targetEnd: target <= clip.start ? clip.end : target,
        bpm: bpm,
        beatTrim: beatTrim,
      );
    } on ArgumentError catch (e) {
      _setStatus('Could not loop "${clip.label}": ${e.message}');
      notifyListeners();
      return;
    }
    if (plan.segments.length == 1 &&
        plan.segments.single.duration == clip.duration) {
      _setStatus(
        '"${clip.label}" already covers to '
        '${_formatDuration(clip.end)}; nothing to loop.',
      );
      notifyListeners();
      return;
    }
    final repeatIds = [
      for (var i = 1; i < plan.segments.length; i++) 'clip-${++_clipCounter}',
    ];
    try {
      _session.execute(
        core.TransformProjectCommand('Loop music ${clip.label}', (p) {
          var tl = p.timeline;
          final first = plan.segments.first;
          if (first.duration != clip.duration) {
            tl = tl.trimClipEnd(clip.id, first.duration - clip.duration);
          }
          for (var i = 1; i < plan.segments.length; i++) {
            final segment = plan.segments[i];
            tl = tl.addClip(
              track.id,
              clip.copyWith(
                id: repeatIds[i - 1],
                start: segment.start,
                duration: segment.duration,
                keyframeTracks: const [],
                properties: {
                  ...clip.properties,
                  'musicLoopIndex': segment.index,
                },
              ),
            );
          }
          return p.copyWith(timeline: tl).touched(_clock());
        }),
      );
    } on ArgumentError catch (e) {
      _setStatus('Could not loop "${clip.label}": ${e.message}');
      notifyListeners();
      return;
    }
    _setStatus(
      '"${clip.label}" looped ${plan.segments.length}x covering '
      '${_formatDuration(plan.covered)} to '
      '${_formatDuration(plan.end)}'
      '${beatTrim ? (plan.beatTrimApplied ? ', beat-trimmed to ${plan.beats} beats at ${bpm!.round()} BPM' : ' (beat trim kept the exact end)') : ''}. '
      'Preview and export mix the repeats identically.',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Snaps the selected music clip's duration to the nearest whole
  /// number of beats at its recorded BPM, never extending past the
  /// next clip or the source length when known
  /// (`musicSourceSeconds`). One undoable command.
  void beatTrimSelectedMusic() {
    final clip = selectedClip;
    final track = clip == null ? null : trackOfClip(clip.id);
    if (clip == null || track == null || track.type != core.TrackType.audio) {
      _setStatus('Select a music/audio clip first, then beat-trim it.');
      notifyListeners();
      return;
    }
    final bpm = musicBpmOf(clip);
    if (bpm == null) {
      _setStatus(
        'Beat trim needs a BPM on "${clip.label}" — set one in '
        'the Audio sheet first, or run Detect beats there.',
      );
      notifyListeners();
      return;
    }
    var snapped = snapDurationToBeatGrid(clip.duration, bpm);
    // Cap: next clip on the track, and the source media length.
    var cap = snapped;
    for (final other in track.clips) {
      if (other.start > clip.start) {
        final room = other.start - clip.start;
        if (room < cap) cap = room;
      }
    }
    final sourceSeconds = clip.properties['musicSourceSeconds'];
    if (sourceSeconds is num) {
      final roomSeconds =
          (sourceSeconds.toDouble() - clip.sourceIn.inMicroseconds / 1e6) /
          clip.speed;
      final room = Duration(microseconds: (roomSeconds * 1e6).round());
      if (room < cap) cap = room;
    }
    if (snapped > cap) {
      snapped = snapDurationToBeatGrid(cap, bpm, mode: BeatSnap.floor);
    }
    if (snapped <= Duration.zero || snapped == clip.duration) {
      _setStatus(
        snapped == clip.duration
            ? '"${clip.label}" is already '
                  '${wholeBeatsIn(clip.duration, bpm)} beats at '
                  '${bpm.round()} BPM.'
            : 'No whole beat at ${bpm.round()} BPM fits before '
                  'the next clip/source end; "${clip.label}" '
                  'unchanged.',
      );
      notifyListeners();
      return;
    }
    try {
      _session.execute(
        core.TransformProjectCommand('Beat-trim ${clip.label}', (p) {
          final tl = p.timeline.trimClipEnd(clip.id, snapped - clip.duration);
          return p.copyWith(timeline: tl).touched(_clock());
        }),
      );
    } on ArgumentError catch (e) {
      _setStatus('Could not beat-trim "${clip.label}": ${e.message}');
      notifyListeners();
      return;
    }
    _setStatus(
      '"${clip.label}" beat-trimmed to '
      '${wholeBeatsIn(snapped, bpm)} beats '
      '(${_formatDuration(snapped)}) at ${bpm.round()} BPM.',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Adds another clip for an already-imported bin asset.
  void addBinAssetToTimeline(String mediaId) {
    final asset = _bin[mediaId];
    if (asset == null) return;
    _appendClipFor(asset);
    _setStatus('Added ${asset.displayName} to the timeline again.');
    notifyListeners();
    _refreshPreview();
  }

  // --- project/media depth (slice 11) ---------------------------------
  // Link/copy health, missing-media detection, relink/repair.
  // Core decides (media_link.dart); here we stat/hash/probe.

  /// Health of every project media asset (sync, size/mtime;
  /// hash-verified on restore/relink). Missing counts only
  /// when identity was recorded or a restore pass verified it,
  /// so a just-probed import is never reported missing.
  List<core.MediaHealth> get mediaHealth =>
      core.projectMediaHealth(project, (asset) {
        // Mobile linked media: asset.uri is the durable
        // original reference (content:// / bookmarked file);
        // health observes the resolved usable path in the bin.
        // No bin entry = not resolved (missing until restore
        // resolves it or the user relinks).
        final binAsset = _bin[asset.id];
        if (asset.uri.startsWith('content://') || asset.linkBookmark != null) {
          return binAsset == null
              ? const core.MediaFileObservation.missing()
              : observeMediaFileSync(binAsset.uri);
        }
        return binAsset != null && !asset.hasIdentity
            ? const core.MediaFileObservation(exists: true)
            : observeMediaFileSync(asset.uri);
      });

  /// Missing media the user must relink (honest list for UI).
  List<core.MediaHealth> get missingMedia => [
    for (final health in mediaHealth)
      if (health.isMissing &&
          (health.asset?.hasIdentity == true ||
              _verifiedMissingIds.contains(health.mediaId) ||
              health.availability == core.MediaAvailability.missingReference))
        health,
  ];

  /// Present-but-changed media (identity mismatch).
  List<core.MediaHealth> get changedMedia => [
    for (final health in mediaHealth)
      if (health.availability == core.MediaAvailability.changed) health,
  ];

  bool get hasMissingMedia => missingMedia.isNotEmpty;

  /// Rebuilds the media bin from the project's asset records
  /// when a draft opens: present files are probed back into
  /// the bin, missing/changed files are listed honestly in
  /// [missingMedia]/[changedMedia] and the status line.
  /// Returns (restored, missing, changed) counts.
  Future<({int restored, int missing, int changed})> restoreMediaBin() async {
    var restored = 0;
    var missing = 0;
    var changed = 0;
    for (final asset in project.mediaAssets) {
      if (_bin.containsKey(asset.id)) continue;
      // Mobile linked media (slice B): resolve the original
      // through the bridge first (Android persistable URI ->
      // refreshed working copy; iOS bookmark -> scoped path).
      // A broken link is missing media, surfaced for relink.
      var usablePath = asset.uri;
      if (asset.mode == core.MediaReferenceMode.linked &&
          (asset.uri.startsWith('content://') || asset.linkBookmark != null)) {
        final resolved = await nativeBridge?.resolveLinkedMedia(
          linkUri: asset.uri,
          linkBookmark: asset.linkBookmark,
        );
        if (resolved == null) {
          _verifiedMissingIds.add(asset.id);
          missing++;
          continue;
        }
        usablePath = resolved;
      }
      final observed = await observeMediaFile(usablePath);
      final health = core.evaluateMediaHealth(asset, observed);
      if (health.isMissing) {
        _verifiedMissingIds.add(asset.id);
        missing++;
        continue;
      }
      if (health.availability == core.MediaAvailability.changed) {
        changed++;
      }
      try {
        final json = await gateway.probeJson(usablePath);
        final probed = media.FfprobeParser.parseAsset(
          json,
          id: asset.id,
          uri: usablePath,
          importedAt: _clock().toUtc(),
        );
        if (probed.kind.name != asset.kind.name) {
          _verifiedMissingIds.add(asset.id);
          missing++;
          continue;
        }
        _bin[asset.id] = probed;
        _verifiedMissingIds.remove(asset.id);
        restored++;
      } on Object {
        _verifiedMissingIds.add(asset.id);
        missing++;
      }
    }
    if (missing > 0 || changed > 0) {
      _setStatus(
        'Project media: $restored restored'
        '${missing > 0 ? ', $missing missing — relink before exporting' : ''}'
        '${changed > 0 ? ', $changed changed on disk — accept or relink' : ''}.',
      );
    } else if (restored > 0) {
      _setStatus('Project media restored: $restored file(s) present.');
    }
    notifyListeners();
    _refreshPreview();
    return (restored: restored, missing: missing, changed: changed);
  }

  Future<core.RelinkCandidate> _probeCandidate(String path) async {
    final json = await gateway.probeJson(path);
    final probed = media.FfprobeParser.parseAsset(
      json,
      id: 'relink-candidate',
      uri: path,
      importedAt: _clock().toUtc(),
    );
    final observed = await observeMediaFile(path);
    return core.RelinkCandidate(
      uri: path,
      kind: core.MediaKind.values.byName(probed.kind.name),
      duration: probed.duration,
      width: probed.probe.displayWidth,
      height: probed.probe.displayHeight,
      fileSizeBytes: observed.fileSizeBytes,
      fileModifiedAt: observed.fileModifiedAt,
      contentHash: observed.contentHash,
    );
  }

  /// Validates [path] as a replacement for [mediaId] without
  /// changing the project (UI shows warnings, then confirms).
  Future<core.RelinkVerdict> checkRelink(String mediaId, String path) async {
    final asset = project.mediaById(mediaId);
    if (asset == null) {
      return core.RelinkVerdict(
        refusals: ['Media "$mediaId" is not in this project.'],
      );
    }
    try {
      final candidate = await _probeCandidate(path.trim());
      return core.validateRelink(
        asset,
        candidate,
        requiredSourceOut: core.requiredSourceOutFor(project, mediaId),
      );
    } on Object catch (e) {
      return core.RelinkVerdict(
        refusals: ['Replacement could not be probed: $e'],
      );
    }
  }

  /// Relinks [mediaId] to [path]. Refusals never apply;
  /// warnings apply only with [acceptWarnings]. One undoable
  /// command; the bin entry follows the new file.
  Future<bool> relinkMedia(
    String mediaId,
    String path, {
    bool acceptWarnings = false,
    core.MediaReferenceMode mode = core.MediaReferenceMode.linked,
  }) async {
    final asset = project.mediaById(mediaId);
    if (asset == null) {
      _setStatus('Relink failed: media "$mediaId" is not in this project.');
      notifyListeners();
      return false;
    }
    final core.RelinkCandidate candidate;
    try {
      candidate = await _probeCandidate(path.trim());
    } on Object catch (e) {
      _setStatus('Relink failed: replacement could not be probed ($e).');
      notifyListeners();
      return false;
    }
    final verdict = core.validateRelink(
      asset,
      candidate,
      requiredSourceOut: core.requiredSourceOutFor(project, mediaId),
    );
    if (verdict.isRefused) {
      _setStatus('Relink refused: ${verdict.summary}');
      notifyListeners();
      return false;
    }
    if (verdict.needsConfirmation && !acceptWarnings) {
      _setStatus(
        'Relink needs confirmation: ${verdict.summary} '
        'Confirm to relink "${asset.displayName}" anyway.',
      );
      notifyListeners();
      return false;
    }
    var effectiveCandidate = candidate;
    String? originalUri;
    if (mode == core.MediaReferenceMode.copied) {
      try {
        final libraryDir =
            mediaLibraryDir ??
            Directory(
              nativeBridge != null
                  ? await nativeBridge!.importsDir()
                  : '${Directory.systemTemp.path}/tongcut-imported-media',
            );
        final copyPath = await copyMediaIntoProject(
          sourcePath: candidate.uri,
          libraryDir: libraryDir,
          projectId: project.id,
          mediaId: mediaId,
        );
        originalUri = candidate.uri;
        final observed = await observeMediaFile(copyPath);
        effectiveCandidate = core.RelinkCandidate(
          uri: copyPath,
          kind: candidate.kind,
          duration: candidate.duration,
          width: candidate.width,
          height: candidate.height,
          fileSizeBytes: observed.fileSizeBytes,
          fileModifiedAt: observed.fileModifiedAt,
          contentHash: observed.contentHash,
        );
      } on FileSystemException catch (e) {
        _setStatus('Relink failed: could not copy replacement (${e.message}).');
        notifyListeners();
        return false;
      }
    }
    final replacement = core.relinkedAsset(
      asset,
      effectiveCandidate,
      mode: mode,
      originalUri: originalUri,
    );
    _session.execute(core.RelinkMediaCommand([replacement]));
    _verifiedMissingIds.remove(mediaId);
    try {
      final json = await gateway.probeJson(replacement.uri);
      _bin[mediaId] = media.FfprobeParser.parseAsset(
        json,
        id: mediaId,
        uri: replacement.uri,
        importedAt: _clock().toUtc(),
      );
    } on Object {
      _bin.remove(mediaId);
    }
    _setStatus(
      'Relinked "${asset.displayName}" to ${replacement.uri} '
      '(${mode.name})${verdict.warnings.isEmpty ? '' : ' — accepted: ${verdict.warnings.join(' ')}'} '
      '(undoable).',
    );
    notifyListeners();
    _refreshPreview();
    return true;
  }

  /// Relinks every missing asset found in [folderPath]
  /// (hash → name+size → unique name; ambiguous/unmatched are
  /// reported, never guessed). Matched candidates are probed
  /// and validated; refusals are skipped and reported. All
  /// applied relinks are one undoable command.
  Future<({int relinked, int unmatched, int ambiguous, int refused})>
  relinkAllFromFolder(String folderPath) async {
    final missingAssets = [
      for (final health in missingMedia)
        if (health.asset != null) health.asset!,
    ];
    if (missingAssets.isEmpty) {
      _setStatus('No missing media to relink.');
      notifyListeners();
      return (relinked: 0, unmatched: 0, ambiguous: 0, refused: 0);
    }
    final RelinkFolderScan scan;
    try {
      scan = await scanRelinkFolderDetailed(folderPath.trim());
    } on FileSystemException catch (e) {
      _setStatus('Relink-all failed: ${e.message} (${e.path}).');
      notifyListeners();
      return (
        relinked: 0,
        unmatched: missingAssets.length,
        ambiguous: 0,
        refused: 0,
      );
    }
    final plan = core.planFolderRelink(missingAssets, scan.candidates);
    final replacements = <core.MediaAsset>[];
    final notes = <String>[];
    var refused = 0;
    for (final match in plan.matches) {
      try {
        final candidate = await _probeCandidate(match.candidate.uri);
        final verdict = core.validateRelink(
          match.asset,
          candidate,
          requiredSourceOut: core.requiredSourceOutFor(project, match.asset.id),
        );
        if (verdict.isRefused) {
          refused++;
          notes.add('"${match.asset.displayName}" refused: ${verdict.summary}');
          continue;
        }
        if (verdict.warnings.isNotEmpty) {
          notes.add(
            '"${match.asset.displayName}" (${match.matchedBy}): '
            '${verdict.warnings.join(' ')}',
          );
        }
        replacements.add(core.relinkedAsset(match.asset, candidate));
      } on Object catch (e) {
        refused++;
        notes.add('"${match.asset.displayName}" could not be probed: $e');
      }
    }
    if (replacements.isNotEmpty) {
      _session.execute(
        core.RelinkMediaCommand(
          replacements,
          labelOverride: 'Relink ${replacements.length} media files',
        ),
      );
      for (final replacement in replacements) {
        _verifiedMissingIds.remove(replacement.id);
        try {
          final json = await gateway.probeJson(replacement.uri);
          _bin[replacement.id] = media.FfprobeParser.parseAsset(
            json,
            id: replacement.id,
            uri: replacement.uri,
            importedAt: _clock().toUtc(),
          );
        } on Object {
          _bin.remove(replacement.id);
        }
      }
    }
    _setStatus(
      'Relink-all from $folderPath: ${replacements.length} relinked, '
      '${plan.unmatched.length} not found, '
      '${plan.ambiguous.length} ambiguous (relink those by hand), '
      '$refused refused.'
      '${scan.truncated ? ' Folder scan hit its cap (${scan.candidates.length} files, ${scan.foldersVisited} folders, recursive) — a match may be beyond it; relink from a narrower folder.' : ' Scanned ${scan.candidates.length} files in ${scan.foldersVisited} folders (recursive).'}'
      '${notes.isEmpty ? '' : ' ${notes.join(' ')}'}',
    );
    notifyListeners();
    _refreshPreview();
    return (
      relinked: replacements.length,
      unmatched: plan.unmatched.length,
      ambiguous: plan.ambiguous.length,
      refused: refused,
    );
  }

  /// Accepts a changed-on-disk file as the media (refreshes
  /// recorded identity, undoable). The alternative is relink.
  Future<bool> acceptChangedMedia(String mediaId) async {
    final asset = project.mediaById(mediaId);
    if (asset == null) return false;
    final observed = await observeMediaFile(asset.uri);
    if (!observed.exists) {
      _setStatus(
        'Cannot accept "${asset.displayName}": the file is missing. '
        'Relink it instead.',
      );
      notifyListeners();
      return false;
    }
    _session.execute(
      core.RelinkMediaCommand([
        asset.copyWith(
          fileSizeBytes: observed.fileSizeBytes,
          fileModifiedAt: observed.fileModifiedAt,
          contentHash: observed.contentHash,
          proxyUri: null,
        ),
      ], labelOverride: 'Accept changed media'),
    );
    _setStatus(
      'Accepted changed file for "${asset.displayName}" '
      '(identity refreshed, undoable).',
    );
    notifyListeners();
    _refreshPreview();
    return true;
  }

  // --- effect plugins (slice 11) --------------------------------------

  /// Plugins registered in this build (sample plugin included).
  List<core.EffectPluginDescriptor> get effectPlugins =>
      effectPluginRegistry.plugins;

  /// Plugin stack on the selected clip + resolutions
  /// (missing/incompatible labelled, never silent).
  List<core.PluginResolution> get selectedPluginResolutions {
    final clip = selectedClip;
    return clip == null ? const [] : pluginResolutionsForClip(clip);
  }

  /// Applies/replaces one plugin effect on the selected clip
  /// with validated [params], undoable. Records plugin id +
  /// version in the project.
  bool setSelectedPluginEffect(
    String pluginId,
    String effectId,
    Map<String, Object?> params,
  ) {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip first, then apply a plugin effect.');
      notifyListeners();
      return false;
    }
    final plugin = effectPluginRegistry.pluginById(pluginId);
    final effect = plugin?.effectById(effectId);
    if (plugin == null || effect == null) {
      _setStatus(
        'Plugin effect "$pluginId/$effectId" is not available in '
        'this build; nothing applied.',
      );
      notifyListeners();
      return false;
    }
    final Map<String, Object?> validated;
    try {
      validated = effect.validateParams(pluginId, params);
    } on FormatException catch (e) {
      _setStatus('Plugin effect refused: ${e.message}');
      notifyListeners();
      return false;
    }
    final stack = [...pluginEffectsForClipOrEmpty(clip)];
    final applied = core.AppliedPluginEffect(
      pluginId: pluginId,
      pluginVersion: plugin.version,
      effectId: effectId,
      params: validated,
    );
    final index = stack.indexWhere(
      (e) => e.pluginId == pluginId && e.effectId == effectId,
    );
    if (index >= 0) {
      stack[index] = applied;
    } else {
      stack.add(applied);
    }
    updateClip(
      clip.id,
      properties: core.pluginEffectsProperties(stack),
      commandLabel: 'Plugin effect',
      status:
          '${effect.label} (${plugin.displayName} v${plugin.version}) '
          'on "${clip.label}" — preview and export compile the '
          'same declarative graph.',
    );
    return true;
  }

  /// Removes one plugin effect from the selected clip (or all
  /// when [pluginId] is null), undoable. Also the way to clear
  /// a missing-plugin effect.
  void removeSelectedPluginEffect([String? pluginId, String? effectId]) {
    final clip = selectedClip;
    if (clip == null) return;
    final stack = [
      for (final e in pluginEffectsForClipOrEmpty(clip))
        if (pluginId != null &&
            !(e.pluginId == pluginId &&
                (effectId == null || e.effectId == effectId)))
          e,
    ];
    updateClip(
      clip.id,
      properties: core.pluginEffectsProperties(stack),
      commandLabel: 'Plugin effect',
      status: pluginId == null
          ? 'Plugin effects cleared on "${clip.label}".'
          : 'Plugin effect removed from "${clip.label}".',
    );
  }

  /// Adds a timed effect-range clip carrying one plugin effect.
  core.Clip? addPluginEffectRangeClip({
    required String pluginId,
    required String effectId,
    Map<String, Object?> params = const {},
    Duration duration = const Duration(seconds: 3),
  }) {
    final plugin = effectPluginRegistry.pluginById(pluginId);
    final effect = plugin?.effectById(effectId);
    if (plugin == null || effect == null) {
      _setStatus(
        'Plugin effect "$pluginId/$effectId" is not available in '
        'this build; nothing added.',
      );
      notifyListeners();
      return null;
    }
    final validated = effect.validateParams(pluginId, params);
    return _addGeneratedClip(
      type: core.TrackType.effect,
      trackName: 'Effects',
      idPrefix: 'effect',
      label: effect.label,
      duration: duration,
      properties: {
        'effect': 'plugin',
        ...core.pluginEffectsProperties([
          core.AppliedPluginEffect(
            pluginId: pluginId,
            pluginVersion: plugin.version,
            effectId: effectId,
            params: validated,
          ),
        ]),
      },
      status:
          '${effect.label} range added at the playhead for '
          '${duration.inSeconds}s (whole frame in export; preview '
          'graph still at the playhead).',
    );
  }

  // --- desktop/tablet input (slice 8) -----------------------------------
  // Drag-drop import, bin placement at a drop point, and the
  // navigation actions keyboard shortcuts / menus drive. All edits
  // are the same undoable commands as the touch UI.

  /// Imports files dropped from the OS file manager (or another
  /// app) through the exact probe/validate path as picked files.
  /// Each file is imported or refused by name — the summary status
  /// states both counts, and [refusedOverCap] files past the drop
  /// cap are counted, never silently dropped.
  Future<({int imported, int refused})> importDroppedFiles(
    List<String> paths, {
    int refusedOverCap = 0,
    core.MediaReferenceMode? mode,
  }) async {
    if (paths.isEmpty) {
      _setStatus(
        refusedOverCap > 0
            ? 'Drop refused: $refusedOverCap file(s) over the '
                  'per-drop limit, nothing imported.'
            : 'Drop contained no importable files; nothing imported.',
      );
      notifyListeners();
      return (imported: 0, refused: refusedOverCap);
    }
    var imported = 0;
    final refusals = <String>[];
    for (final path in paths) {
      if (await importFile(path, mode: mode)) {
        imported++;
      } else {
        // importFile already set the honest per-file reason.
        refusals.add(status);
      }
    }
    final refused = refusals.length + refusedOverCap;
    _setStatus(
      'Dropped ${paths.length + refusedOverCap} file(s): '
      '$imported imported to the timeline'
      '${refused == 0 ? '.' : ', $refused refused'
                '${refusedOverCap > 0 ? ' ($refusedOverCap over the per-drop limit)' : ''}'
                '${refusals.isEmpty ? '.' : ': ${refusals.join(' ')}'}'}',
    );
    notifyListeners();
    return (imported: imported, refused: refused);
  }

  /// Places a bin asset at an explicit timeline position (drag
  /// from the media bin onto a lane). Audio goes to an audio lane,
  /// everything else to a video lane; a drop on the wrong lane
  /// kind, a locked lane, or an occupied span is refused with the
  /// reason and the project is untouched. Undoable.
  bool addBinAssetAt(String mediaId, {required Duration at, String? trackId}) {
    final asset = _bin[mediaId];
    if (asset == null) {
      _setStatus('Drop refused: that media is not in the bin.');
      notifyListeners();
      return false;
    }
    final wantType = asset.kind.name == 'audio'
        ? core.TrackType.audio
        : core.TrackType.video;
    core.Track? track;
    if (trackId != null) {
      track = timeline.tracks.where((t) => t.id == trackId).firstOrNull;
      if (track == null) {
        _setStatus('Drop refused: that track no longer exists.');
        notifyListeners();
        return false;
      }
      if (track.type != wantType) {
        _setStatus(
          'Drop refused: "${asset.displayName}" is '
          '${asset.kind.name} media and belongs on a '
          '${wantType.name} track, not ${track.type.name}.',
        );
        notifyListeners();
        return false;
      }
    } else {
      track = timeline.tracks.where((t) => t.type == wantType).firstOrNull;
    }
    if (track != null && track.locked) {
      _setStatus('Drop refused: the ${wantType.name} track is locked.');
      notifyListeners();
      return false;
    }
    final start = at.isNegative ? Duration.zero : at;
    final duration = asset.duration ?? const Duration(seconds: 3);
    final clipId = 'clip-${++_clipCounter}';
    final coreAsset = core.MediaAsset.fromJson(asset.toCoreMediaJson());
    try {
      _session.execute(
        core.TransformProjectCommand('Place ${asset.displayName}', (p) {
          var next = p.mediaById(asset.id) == null ? p.addMedia(coreAsset) : p;
          var tl = next.timeline;
          var target = track == null
              ? tl.tracks.where((t) => t.type == wantType).firstOrNull
              : tl.tracks.where((t) => t.id == track!.id).firstOrNull;
          if (target == null) {
            target = core.Track(
              id: 'track-${wantType.name}-imported',
              type: wantType,
              name: wantType.name,
            );
            tl = tl.addTrack(target);
          }
          tl = tl.addClip(
            target.id,
            core.Clip(
              id: clipId,
              start: start,
              duration: duration,
              mediaId: asset.id,
              label: asset.displayName,
            ),
          );
          return next.copyWith(timeline: tl).touched(_clock());
        }),
      );
    } on ArgumentError catch (e) {
      _setStatus(
        'Drop refused: "${asset.displayName}" does not fit there '
        '(${e.message}). Drop it on a free span.',
      );
      notifyListeners();
      return false;
    } on StateError catch (e) {
      _setStatus('Drop refused: ${e.message}');
      notifyListeners();
      return false;
    }
    _selectedClipId = clipId;
    _setStatus(
      'Placed "${asset.displayName}" at '
      '${(start.inMicroseconds / 1e6).toStringAsFixed(1)}s on the '
      '${wantType.name} track (undoable).',
    );
    notifyListeners();
    _refreshPreview();
    return true;
  }

  /// Splits the selected clip at the playhead (shortcut/menu twin
  /// of the timeline Split button; same core op, undoable).
  bool splitSelectedAtPlayhead() {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip, then split at the playhead.');
      notifyListeners();
      return false;
    }
    if (_playhead <= clip.start || _playhead >= clip.end) {
      _setStatus('Move the playhead inside "${clip.label}" to split it.');
      notifyListeners();
      return false;
    }
    var n = 1;
    while (timeline.clipById('${clip.id}-split-$n') != null) {
      n++;
    }
    final newId = '${clip.id}-split-$n';
    try {
      _session.execute(
        core.TransformProjectCommand(
          'Split ${clip.label}',
          (p) => p
              .copyWith(
                timeline: p.timeline.splitClip(
                  clip.id,
                  _playhead,
                  newClipId: newId,
                ),
              )
              .touched(_clock()),
        ),
      );
    } on ArgumentError catch (e) {
      _setStatus('Split rejected: ${e.message}');
      notifyListeners();
      return false;
    } on StateError catch (e) {
      _setStatus('Split rejected: ${e.message}');
      notifyListeners();
      return false;
    }
    _selectedClipId = newId;
    _setStatus(
      'Split "${clip.label}" at '
      '${(_playhead.inMicroseconds / 1e6).toStringAsFixed(1)}s '
      '(undoable).',
    );
    notifyListeners();
    _refreshPreview();
    return true;
  }

  /// Moves the playhead by [delta], clamped to the timeline.
  void seekBy(Duration delta) => setPlayhead(_playhead + delta);

  /// One frame at the project fps (arrow-key stepping).
  Duration get frameStep => Duration(
    microseconds: (Duration.microsecondsPerSecond / project.fps).round(),
  );

  /// Jumps to the next/previous marker (wrapping), or says there
  /// are none. Returns the marker landed on.
  core.TimelineMarker? jumpMarker({required bool next}) {
    if (timeline.markers.isEmpty) {
      _setStatus('No markers yet — press M to add one at the playhead.');
      notifyListeners();
      return null;
    }
    final marker = next
        ? timeline.nextMarker(_playhead) ?? timeline.markers.first
        : timeline.previousMarker(_playhead) ?? timeline.markers.last;
    setPlayhead(marker.time);
    _setStatus(
      'Marker "${marker.label}" at '
      '${(marker.time.inMicroseconds / 1e6).toStringAsFixed(1)}s.',
    );
    notifyListeners();
    return marker;
  }

  /// Selects the next/previous clip in timeline order (start,
  /// then track order), wrapping; moves the playhead to its start
  /// so preview/inspector follow the selection.
  core.Clip? selectAdjacentClip({required bool next}) {
    final ordered =
        <core.Clip>[for (final track in timeline.tracks) ...track.clips]
          ..sort((a, b) {
            final byStart = a.start.compareTo(b.start);
            return byStart != 0 ? byStart : a.id.compareTo(b.id);
          });
    if (ordered.isEmpty) {
      _setStatus('No clips yet — import media first.');
      notifyListeners();
      return null;
    }
    final current = ordered.indexWhere((c) => c.id == _selectedClipId);
    final index = current < 0
        ? (next ? 0 : ordered.length - 1)
        : (current + (next ? 1 : -1) + ordered.length) % ordered.length;
    final clip = ordered[index];
    _selectedClipId = clip.id;
    setPlayhead(clip.start);
    _setStatus(
      'Selected "${clip.label}" '
      '(${index + 1} of ${ordered.length}).',
    );
    notifyListeners();
    return clip;
  }

  // --- timeline editing -------------------------------------------------

  /// Applies a timeline produced by the timeline widget (split / trim
  /// / move / reorder / mute / lock) as one undoable command.
  /// Consecutive drag updates coalesce via mergeKey.
  void applyTimeline(core.Timeline next) {
    if (next == timeline) return;
    _session.execute(
      core.TransformProjectCommand(
        'Edit timeline',
        (p) => p.copyWith(timeline: next).touched(_clock()),
        mergeKey: 'timeline-drag',
      ),
    );
    notifyListeners();
    _refreshPreview();
  }

  void selectClip(String? clipId) {
    _selectedClipId = clipId;
    notifyListeners();
  }

  void setPlayhead(Duration time) {
    final clamped = time.isNegative
        ? Duration.zero
        : time > timeline.duration
        ? timeline.duration
        : time;
    if (clamped == _playhead) return;
    _playhead = clamped;
    notifyListeners();
    _refreshPreview();
    if (_playing) _schedulePreviewAudioRestart('seek');
  }

  void _pruneSelection() {
    if (_selectedClipId != null &&
        timeline.clipById(_selectedClipId!) == null) {
      _selectedClipId = null;
    }
  }

  void undo() {
    if (_session.undo()) {
      _pruneSelection();
      _setStatus('Undid: ${_session.redoLabel ?? 'edit'}');
      notifyListeners();
      _refreshPreview();
    }
  }

  void redo() {
    if (_session.redo()) {
      _pruneSelection();
      _setStatus('Redid: ${_session.undoLabel ?? 'edit'}');
      notifyListeners();
      _refreshPreview();
    }
  }

  /// One undoable canvas-depth edit (crop/rotate/flip/zoom/pan,
  /// background, frame, ratio): [update] maps the current canvas
  /// to the next; invalid combinations throw [ArgumentError] from
  /// the model and nothing is recorded.
  void updateCanvas(
    String label,
    core.CanvasSettings Function(core.CanvasSettings canvas) update,
  ) {
    final next = update(project.canvas);
    if (next == project.canvas) return;
    _session.execute(
      core.TransformProjectCommand(
        label,
        (p) => p.copyWith(canvas: next).touched(_clock()),
      ),
    );
    _setStatus('$label (undoable; preview and export share the canvas).');
    notifyListeners();
    _refreshPreview();
  }

  /// Ratio preset preserving the canvas transform/background/frame.
  void setCanvasRatio(core.CanvasSettings preset) {
    updateCanvas(
      'Change canvas ratio',
      (c) => c.copyWith(
        width: preset.width,
        height: preset.height,
        ratio: preset.ratio,
      ),
    );
  }

  /// Original ratio: canvas matches the first base clip's source
  /// dimensions (depth settings preserved). False with status when
  /// no video clip is imported yet.
  bool setCanvasOriginal() {
    for (final track in timeline.tracks) {
      if (track.type != core.TrackType.video) continue;
      for (final clip in track.clips) {
        final asset = clip.mediaId == null ? null : _bin[clip.mediaId];
        final w = asset?.probe.displayWidth;
        final h = asset?.probe.displayHeight;
        if (w != null && h != null && w > 0 && h > 0) {
          updateCanvas(
            'Canvas original ratio',
            (c) => c.copyWith(
              width: w,
              height: h,
              ratio: core.CanvasRatio.original,
            ),
          );
          return true;
        }
      }
    }
    _setStatus('Import a video clip first — Original matches its size.');
    notifyListeners();
    return false;
  }

  /// Custom canvas size (depth settings preserved).
  void setCanvasCustom(int width, int height) {
    updateCanvas(
      'Canvas custom size',
      (c) => c.copyWith(
        width: width,
        height: height,
        ratio: core.CanvasRatio.custom,
      ),
    );
  }

  /// Clears crop/rotate/flip/zoom/pan, background and frame back
  /// to the plain canvas (ratio/size kept), one undoable command.
  void resetCanvasDepth() {
    updateCanvas(
      'Reset canvas',
      (c) => core.CanvasSettings(
        width: c.width,
        height: c.height,
        ratio: c.ratio,
        backgroundColorArgb: c.backgroundColorArgb,
      ),
    );
  }

  /// Sets the canvas background image from [path] (validated to
  /// exist; export refuses later if it vanishes). One undoable
  /// command.
  bool setCanvasBackgroundImage(String path) {
    final trimmed = path.trim();
    if (trimmed.isEmpty || !File(trimmed).existsSync()) {
      _setStatus('Background image not found: $trimmed');
      notifyListeners();
      return false;
    }
    updateCanvas(
      'Canvas background image',
      (c) => c.copyWith(
        backgroundKind: core.CanvasBackgroundKind.image,
        backgroundImagePath: trimmed,
      ),
    );
    return true;
  }

  /// Picks a background image with the system picker (mobile).
  Future<bool> pickCanvasBackgroundImage() async {
    final bridge = nativeBridge;
    if (bridge == null) {
      _setStatus('File picker is not available here; enter an image path.');
      notifyListeners();
      return false;
    }
    final paths = await bridge.pickMedia(gallery: true);
    if (paths.isEmpty) return false;
    return setCanvasBackgroundImage(paths.first);
  }

  void setCanvas(core.CanvasSettings canvas) {
    _session.execute(
      core.TransformProjectCommand(
        'Change canvas',
        (p) => p.copyWith(canvas: canvas).touched(_clock()),
      ),
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Applies (or clears, with null) a render filter preset on the
  /// selected clip. Stored in clip properties so it round-trips the
  /// project format and reaches both preview and export graphs.
  void setSelectedFilter(String? filterName) {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip before applying a filter.');
      notifyListeners();
      return;
    }
    _session.execute(
      core.TransformProjectCommand('Apply filter', (p) {
        final located = p.timeline.locateClip(clip.id);
        if (located == null) return p;
        final (track, current) = located;
        final properties = {...current.properties};
        if (filterName == null) {
          properties.remove('filter');
        } else {
          properties['filter'] = filterName;
        }
        final updated = current.copyWith(properties: properties);
        // updateTrack only allows name/flags; rebuild the timeline
        // with the edited clip in place.
        final tl = core.Timeline(
          tracks: [
            for (final t in p.timeline.tracks)
              if (t.id == track.id)
                t.copyWith(
                  clips: [
                    for (final c in t.clips) c.id == clip.id ? updated : c,
                  ],
                )
              else
                t,
          ],
          transitions: p.timeline.transitions,
          markers: p.timeline.markers,
        );
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _setStatus(
      filterName == null
          ? 'Filter cleared on "${clip.label}".'
          : 'Filter "$filterName" applied to "${clip.label}" '
                '(preview and export share the render graph).',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Colour grade saved on [clip] (N4a), identity when none or
  /// unreadable (fail closed to ungraded in the editor; export
  /// refuses unreadable grades instead of dropping them).
  ColourGradeNode colourGradeFor(core.Clip? clip) {
    try {
      // An adjustment clip's grade lives in its layer settings;
      // the Filters sheet edits it through this same getter /
      // setter pair, so every grade tab works on layers too.
      if (isAdjustmentClip(clip)) {
        return adjustmentLayerForClip(clip)!.grade;
      }
      return colourGradeForClip(clip);
    } on Object {
      return ColourGradeNode();
    }
  }

  /// Adjustment-layer settings on the selected clip, null when
  /// the selection is not an adjustment clip (or unreadable —
  /// export refuses unreadable layers).
  AdjustmentLayerSettings? get selectedAdjustmentLayer =>
      adjustmentLayerForClipOrNull(selectedClip);

  /// True when the selected clip is an adjustment layer.
  bool get selectedIsAdjustment => isAdjustmentClip(selectedClip);

  /// All adjustment-layer clips, track then timeline order.
  List<core.Clip> get adjustmentClips => [
    for (final track in timeline.tracks)
      if (track.type == core.TrackType.effect)
        for (final clip in track.clips)
          if (isAdjustmentClip(clip)) clip,
  ];

  ColourGradeNode get selectedColourGrade => colourGradeFor(selectedClip);

  /// Saves [grade] on the selected clip as one undoable command
  /// (identity clears it). Stored in clip properties so it
  /// round-trips the project format and reaches the shared
  /// preview/export render graph.
  void setSelectedColourGrade(ColourGradeNode grade, {String? packFilterId}) {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip before adjusting colour.');
      notifyListeners();
      return;
    }
    if (isAdjustmentClip(clip)) {
      final settings =
          adjustmentLayerForClipOrNull(clip) ??
          AdjustmentLayerSettings(grade: ColourGradeNode());
      updateClip(
        clip.id,
        properties: {
          adjustmentLayerProperty: settings.copyWith(grade: grade).toJson(),
          'packFilterId': null,
        },
        commandLabel: 'Adjust layer grade',
        status: grade.isIdentity
            ? 'Adjustment layer "${clip.label}" grade cleared '
                  '(layer kept; it changes nothing until graded).'
            : 'Adjustment layer "${clip.label}" grade updated '
                  '(grades every track below it in preview and '
                  'export).',
      );
      return;
    }
    _session.execute(
      core.TransformProjectCommand('Adjust colour', (p) {
        final located = p.timeline.locateClip(clip.id);
        if (located == null) return p;
        final (track, current) = located;
        final properties = {...current.properties};
        if (grade.isIdentity) {
          properties.remove(colourGradeProperty);
        } else {
          properties[colourGradeProperty] = grade.toJson();
        }
        // The pack-filter id only survives while the grade is the
        // one that preset produced; any manual grade edit clears it.
        if (packFilterId == null) {
          properties.remove('packFilterId');
        } else {
          properties['packFilterId'] = packFilterId;
          properties.remove('filter');
        }
        final updated = current.copyWith(properties: properties);
        final tl = core.Timeline(
          tracks: [
            for (final t in p.timeline.tracks)
              if (t.id == track.id)
                t.copyWith(
                  clips: [
                    for (final c in t.clips) c.id == clip.id ? updated : c,
                  ],
                )
              else
                t,
          ],
          transitions: p.timeline.transitions,
          markers: p.timeline.markers,
        );
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _setStatus(
      grade.isIdentity
          ? 'Colour grade cleared on "${clip.label}".'
          : 'Colour grade applied to "${clip.label}" '
                '(preview and export share the render graph).',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Installs bundled LUT [bundled] and applies it to the selected
  /// clip at [intensity]. Returns false with an honest status on
  /// failure; the grade is untouched then.
  Future<bool> applyBundledLut(
    BundledLut bundled, {
    double intensity = 1,
  }) async {
    try {
      final dir = await resolveLutsDirectory();
      final installed = await installBundledLut(bundled, lutsDirectory: dir);
      setSelectedColourGrade(
        selectedColourGrade.copyWith(
          lutPath: installed.path,
          lutName: installed.name,
          lutIntensity: intensity,
        ),
      );
      return true;
    } on Object catch (e) {
      _setStatus('Bundled LUT "${bundled.name}" failed to install: $e');
      notifyListeners();
      return false;
    }
  }

  /// Validates + installs the `.cube` file at [path] and applies it
  /// to the selected clip. Malformed files are rejected with the
  /// parser error in [status]; nothing is stored.
  Future<bool> importLut(String path, {double intensity = 1}) async {
    try {
      final dir = await resolveLutsDirectory();
      final installed = await importLutFile(path, lutsDirectory: dir);
      setSelectedColourGrade(
        selectedColourGrade.copyWith(
          lutPath: installed.path,
          lutName: installed.name,
          lutIntensity: intensity,
        ),
      );
      _setStatus(
        'LUT "${installed.name}" imported and applied '
        '(size ${installed.lut.size}'
        '${installed.lut.warnings.isEmpty ? '' : '; ${installed.lut.warnings.join('; ')}'}).',
      );
      notifyListeners();
      return true;
    } on Object catch (e) {
      _setStatus('LUT import rejected: $e');
      notifyListeners();
      return false;
    }
  }

  /// Picks a `.cube` file with the system picker (mobile) and
  /// imports it. False when no picker exists on this platform.
  Future<bool> importLutFromPicker() async {
    final bridge = nativeBridge;
    if (bridge == null) {
      _setStatus('File picker is not available here; enter a .cube path.');
      notifyListeners();
      return false;
    }
    final paths = await bridge.pickMedia(gallery: false);
    if (paths.isEmpty) return false;
    return importLut(paths.first);
  }

  /// Beauty settings saved on [clip] (K3), identity when none or
  /// when the stored value is unreadable (fail closed to original).
  beauty.BeautySettings beautySettingsFor(core.Clip? clip) {
    final raw = clip?.properties['beauty'];
    if (raw is Map) {
      try {
        return beauty.BeautySettings.fromJson(
          raw.map((k, v) => MapEntry(k.toString(), v)),
        );
      } on Object {
        return beauty.BeautySettings.identity;
      }
    }
    return beauty.BeautySettings.identity;
  }

  beauty.BeautySettings get selectedBeauty => beautySettingsFor(selectedClip);

  /// Saves beauty [settings] on the selected clip as one undoable
  /// command (identity clears them). Stored in clip properties so
  /// they round-trip the project format. Slice 18: beauty renders
  /// on-device (MediaPipe Face Landmarker) in the panel preview
  /// and export pre-render; no-face/unavailable stays labelled.
  void setSelectedBeauty(beauty.BeautySettings settings) {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip before applying beauty.');
      notifyListeners();
      return;
    }
    _session.execute(
      core.TransformProjectCommand('Apply beauty', (p) {
        final located = p.timeline.locateClip(clip.id);
        if (located == null) return p;
        final (track, current) = located;
        final properties = {...current.properties};
        // Colour-only settings are kept: the user may pick a
        // colour before raising its strength slider.
        if (settings.isIdentity && settings.colours.isEmpty) {
          properties.remove('beauty');
        } else {
          properties['beauty'] = settings.toJson();
        }
        final updated = current.copyWith(properties: properties);
        final tl = core.Timeline(
          tracks: [
            for (final t in p.timeline.tracks)
              if (t.id == track.id)
                t.copyWith(
                  clips: [
                    for (final c in t.clips) c.id == clip.id ? updated : c,
                  ],
                )
              else
                t,
          ],
          transitions: p.timeline.transitions,
          markers: p.timeline.markers,
        );
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _setStatus(
      settings.isIdentity && settings.colours.isEmpty
          ? 'Beauty cleared on "${clip.label}".'
          : 'Beauty saved on "${clip.label}" '
                '(${settings.activeParameters.length} effects). '
                'Applied on-device in preview and export.',
    );
    notifyListeners();
  }

  /// Real frame of the selected clip at the playhead (or clip
  /// start) for the beauty panel preview (slice 18). Null when
  /// no clip/media/frame can be read — panel then shows the
  /// labelled synthetic fallback.
  Future<beauty.RgbaImage?> extractSelectedBeautyFrame() async {
    final clip = selectedClip;
    if (clip == null || clip.mediaId == null) return null;
    final asset = _bin[clip.mediaId];
    if (asset == null) return null;
    final local = _playhead - clip.start;
    final clamped = local < Duration.zero
        ? Duration.zero
        : (local > clip.duration ? clip.duration : local);
    final sourceTime =
        clip.sourceIn +
        Duration(microseconds: (clamped.inMicroseconds * clip.speed).round());
    final png = await gateway.extractFrame(
      asset.uri,
      at: sourceTime,
      maxWidth: 640,
    );
    if (png == null) return null;
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final rgba = await uiImageToRgba(frame.image);
    frame.image.dispose();
    codec.dispose();
    return rgba;
  }

  // --- L1 editor tools: audio / text / stickers / effects / captions --
  //
  // Every tool writes real timeline state through one undoable
  // TransformProjectCommand, using the clip property conventions the
  // export planner already reads (textX/textY/fontSizeFraction/
  // textColorArgb/fontId/fontBold/textBox, fadeInMs/fadeOutMs,
  // blurSigma/denoise, effect/effectStrength, volume base value), so
  // preview layers and export agree. Nothing here is a placeholder.

  /// First track of [type], or null when the project has none yet.
  core.Track? trackOfType(core.TrackType type) {
    for (final track in timeline.tracks) {
      if (track.type == type) return track;
    }
    return null;
  }

  /// Track holding clip [clipId], or null.
  core.Track? trackOfClip(String clipId) => timeline.locateClip(clipId)?.$1;

  /// All clips on tracks of [type], in track then timeline order.
  List<core.Clip> clipsOfType(core.TrackType type) => [
    for (final track in timeline.tracks)
      if (track.type == type) ...track.clips,
  ];

  String _toolClipId(String prefix) =>
      '$prefix-${++_clipCounter}-${_clock().microsecondsSinceEpoch}';

  /// First start >= [desired] where a [duration] clip fits on
  /// [track] without overlapping (tracks reject overlaps, so a tool
  /// tap at an occupied playhead lands right after that clip).
  static Duration _placementStart(
    core.Track? track,
    Duration desired,
    Duration duration,
  ) {
    var start = desired.isNegative ? Duration.zero : desired;
    if (track == null) return start;
    var moved = true;
    while (moved) {
      moved = false;
      for (final clip in track.clips) {
        if (start < clip.end && clip.start < start + duration) {
          start = clip.end;
          moved = true;
        }
      }
    }
    return start;
  }

  /// Adds a generated (media-less) clip of [type] at the playhead,
  /// creating the track on first use. Selects the new clip.
  core.Clip _addGeneratedClip({
    required core.TrackType type,
    required String trackName,
    required String idPrefix,
    required String label,
    String? text,
    Duration duration = const Duration(seconds: 3),
    Map<String, Object?> properties = const {},
    required String status,
  }) {
    final clipId = _toolClipId(idPrefix);
    late core.Clip created;
    _session.execute(
      core.TransformProjectCommand('Add $label', (p) {
        var tl = p.timeline;
        var track = tl.tracks.where((t) => t.type == type).firstOrNull;
        if (track == null) {
          var trackId = 'track-${type.name}';
          var suffix = 2;
          while (tl.tracks.any((t) => t.id == trackId)) {
            trackId = 'track-${type.name}-${suffix++}';
          }
          track = core.Track(id: trackId, type: type, name: trackName);
          tl = tl.addTrack(track);
        }
        created = core.Clip(
          id: clipId,
          start: _placementStart(track, _playhead, duration),
          duration: duration,
          label: label,
          text: text,
          properties: properties,
        );
        tl = tl.addClip(track.id, created);
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _selectedClipId = clipId;
    _setStatus(status);
    notifyListeners();
    _refreshPreview();
    return created;
  }

  /// Adds a text clip at the playhead (drawn in preview overlay and
  /// burned in by export drawtext with the bundled OFL font pack).
  /// Returns null and explains in [status] for empty text.
  core.Clip? addTextClip(
    String text, {
    Duration duration = const Duration(seconds: 3),
    double fontSizeFraction = 0.06,
    double textX = 0.05,
    double textY = 0.08,
    int colorArgb = 0xFFFFFFFF,
    String? fontId,
    bool bold = false,
    bool box = false,
    String? textStyleId,
    text.TextAnimationSet? animation,
    TextDecoration? decoration,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      _setStatus('Type some text first, then add it at the playhead.');
      notifyListeners();
      return null;
    }
    return _addGeneratedClip(
      type: core.TrackType.text,
      trackName: 'Text',
      idPrefix: 'text',
      label: trimmed.split('\n').first,
      text: trimmed,
      duration: duration,
      properties: {
        'fontSizeFraction': fontSizeFraction,
        'textX': textX,
        'textY': textY,
        'textColorArgb': colorArgb,
        'fontId': ?fontId,
        'fontBold': bold,
        'textBox': box,
        'textStyleId': ?textStyleId,
        if (animation != null) ...textAnimationProperties(animation),
        if (decoration != null) ...decoration.toProperties(),
      },
      status:
          'Text added at the playhead (undoable; '
          'burned into export with the bundled font pack).',
    );
  }

  /// Adds a manual caption clip at the playhead. Auto captions are
  /// AI and skipped in this build — captions are typed by hand.
  core.Clip? addCaptionClip(
    String text, {
    Duration duration = const Duration(seconds: 3),
    Map<String, Object?>? cueStyleProperties,
  }) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      _setStatus('Type a caption first, then add it at the playhead.');
      notifyListeners();
      return null;
    }
    return _addGeneratedClip(
      type: core.TrackType.caption,
      trackName: 'Captions',
      idPrefix: 'caption',
      label: trimmed.split('\n').first,
      text: trimmed,
      duration: duration,
      properties: {
        ...captionStyleProperties(captionStylePreset),
        ...?cueStyleProperties,
        'captionCueStyleCustomized': ?(cueStyleProperties == null
            ? null
            : true),
      },
      status: cueStyleProperties == null
          ? 'Caption added at the playhead (manual caption; '
                'auto captions are AI and skipped in this build).'
          : 'Caption added with its own cue style (undoable; '
                'track style changes keep it).',
    );
  }

  // --- N4c captions: SRT import/export + style presets ---------------
  //
  // Manual captions only. Auto captions are AI and skipped; the
  // AiProvider.transcribe hook (tongcut_core) stays untouched.

  /// Style preset new manual/imported captions are created with.
  /// When existing caption clips already carry a preset, that is
  /// what the sheet shows as current.
  text.CaptionStylePreset get captionStylePreset {
    for (final clip in clipsOfType(core.TrackType.caption)) {
      // A customized cue's stored preset id is its base, not the
      // track style; the track style comes from uncustomized cues.
      if (captionCueIsCustomized(clip)) continue;
      final preset = captionPresetOf(clip);
      if (preset != null) return preset;
    }
    return text.captionPresetById(_captionStylePresetId) ??
        text.captionStylePresets.first;
  }

  /// Applies [preset] to every caption clip that does not carry
  /// its own per-cue style (one undoable command) and makes it the
  /// style for new captions. Customized cues keep their style —
  /// resetting a cue is the explicit way back to the track style.
  /// Preview overlay and export drawtext read the same stored
  /// properties.
  void applyCaptionStylePreset(text.CaptionStylePreset preset) {
    _captionStylePresetId = preset.id;
    final clips = clipsOfType(core.TrackType.caption);
    if (clips.isEmpty) {
      _setStatus(
        'Caption style "${preset.name}" will apply to captions '
        'you add or import.',
      );
      notifyListeners();
      return;
    }
    final kept = clips.where(captionCueIsCustomized).length;
    final properties = captionStyleProperties(preset);
    _session.execute(
      core.TransformProjectCommand('Apply caption style', (p) {
        final tl = core.Timeline(
          tracks: [
            for (final track in p.timeline.tracks)
              if (track.type == core.TrackType.caption)
                track.copyWith(
                  clips: [
                    for (final clip in track.clips)
                      if (captionCueIsCustomized(clip))
                        clip
                      else
                        clip.copyWith(
                          properties: {...clip.properties, ...properties},
                        ),
                  ],
                )
              else
                track,
          ],
          transitions: p.timeline.transitions,
          markers: p.timeline.markers,
        );
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _setStatus(
      'Caption style "${preset.name}" applied to '
      '${clips.length - kept} caption clip(s)'
      '${kept == 0 ? '' : '; $kept customized cue(s) kept their own style'} '
      '(undoable; preview and export use the same style).',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Applies [properties] as the selected cue's own style (per-cue
  /// caption styling, one undoable command). Only that cue changes;
  /// later track-preset applies preserve it until reset.
  void applyCaptionCueStyle(
    String clipId,
    Map<String, Object?> properties, {
    String? text,
  }) {
    final located = project.timeline.locateClip(clipId);
    if (located == null) return;
    final (_, clip) = located;
    updateClip(
      clipId,
      text: text,
      label: text?.split('\n').first,
      properties: {
        ...properties,
        'captionCueStyleCustomized': true,
        // The preset style JSON no longer describes this cue.
        'captionStyle': null,
      },
      commandLabel: 'Caption cue style',
      status:
          'Cue "${clip.label}" has its own style now (undoable; '
          'track style changes keep it, preview and export match).',
    );
  }

  /// Returns one customized cue to the current track preset
  /// (one undoable command), clearing its per-cue style.
  void resetCaptionCueStyle(String clipId) {
    final located = project.timeline.locateClip(clipId);
    if (located == null) return;
    final (_, clip) = located;
    updateClip(
      clipId,
      properties: {
        ...captionStyleProperties(captionStylePreset),
        'captionCueStyleCustomized': null,
      },
      commandLabel: 'Reset caption cue style',
      status:
          'Cue "${clip.label}" follows the track caption style '
          'again (undoable).',
    );
  }

  // --- Text animation + lyrics highlight ---------------------------
  //
  // Own in/out/loop presets (tongcut_text) stored on the clip; the
  // preview overlay evaluates them at the playhead and export emits
  // drawtext expressions/segments from the same formulas. Lyrics
  // mode restyles manual captions only (auto captions are AI,
  // skipped): current line highlighted, neighbours dimmed.

  /// Animation set on the selected text/caption clip (none when the
  /// selection is not a text/caption clip or carries no animation).
  text.TextAnimationSet get selectedTextAnimation {
    final clip = selectedClip;
    if (clip == null) return text.TextAnimationSet.none;
    return textAnimationForClipOrNone(clip);
  }

  /// Sets [set] on clip [clipId] (one undoable command). An inactive
  /// set removes the stored animation.
  void setClipTextAnimation(String clipId, text.TextAnimationSet set) {
    final located = project.timeline.locateClip(clipId);
    if (located == null) return;
    final (_, clip) = located;
    updateClip(
      clipId,
      properties: {textAnimationProperty: set.isActive ? set.toJson() : null},
      commandLabel: 'Text animation',
      status:
          'Text animation on "${clip.label}": '
          '${describeTextAnimation(set)} (undoable; preview and '
          'export share the same animation).',
    );
  }

  /// Lyrics settings currently applied to captions, if any.
  text.LyricsSettings? get lyricsSettings {
    for (final clip in clipsOfType(core.TrackType.caption)) {
      final settings = lyricsForClipOrNull(clip);
      if (settings != null) return settings;
    }
    return null;
  }

  /// Applies [settings] to every caption clip (one undoable
  /// command). Disabled settings are stored too, so re-enabling
  /// restores the user's highlight colour/dim choices. With no
  /// caption clips yet, explains instead of storing silently.
  void applyLyricsSettings(text.LyricsSettings settings) {
    final clips = clipsOfType(core.TrackType.caption);
    if (clips.isEmpty) {
      _setStatus(
        'Lyrics mode needs caption clips first — add or import '
        'manual captions, then apply lyrics highlight.',
      );
      notifyListeners();
      return;
    }
    _session.execute(
      core.TransformProjectCommand('Lyrics highlight', (p) {
        final tl = core.Timeline(
          tracks: [
            for (final track in p.timeline.tracks)
              if (track.type == core.TrackType.caption)
                track.copyWith(
                  clips: [
                    for (final clip in track.clips)
                      clip.copyWith(
                        properties: {
                          ...clip.properties,
                          lyricsProperty: settings.toJson(),
                        },
                      ),
                  ],
                )
              else
                track,
          ],
          transitions: p.timeline.transitions,
          markers: p.timeline.markers,
        );
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _setStatus(
      settings.enabled
          ? 'Lyrics highlight on for ${clips.length} caption clip(s) '
                '(undoable; current line highlighted, neighbours '
                'dimmed in preview and export).'
          : 'Lyrics highlight off for ${clips.length} caption '
                'clip(s) (undoable).',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Imports SRT [source] as caption clips at their authored times,
  /// styled with the current preset. One undoable command; a parse
  /// error, overlapping cues, or a clash with existing caption
  /// clips imports nothing and [status] says why (fail closed).
  /// Returns how many cues were imported.
  int importSrt(String source) => _importCaptionResult(
    captionClipsFromSrt(
      source,
      preset: captionStylePreset,
      idFor: (_) => _toolClipId('caption'),
    ),
    formatName: 'SRT',
  );

  /// Imports WebVTT [source] as caption clips — same fail-closed,
  /// one-undoable-command contract as [importSrt].
  int importWebVtt(String source) => _importCaptionResult(
    captionClipsFromWebVtt(
      source,
      preset: captionStylePreset,
      idFor: (_) => _toolClipId('caption'),
    ),
    formatName: 'WebVTT',
  );

  int _importCaptionResult(
    CaptionImportResult result, {
    required String formatName,
  }) {
    if (!result.isOk) {
      _setStatus(result.error!);
      notifyListeners();
      return 0;
    }
    final existing = clipsOfType(core.TrackType.caption);
    for (final clip in result.clips) {
      for (final other in existing) {
        if (clip.start < other.end && other.start < clip.end) {
          _setStatus(
            '$formatName import rejected: cue at '
            '${text.formatSrtTimestamp(clip.start)} overlaps the '
            'existing caption "${other.label}". Delete or move it '
            'first; nothing was imported.',
          );
          notifyListeners();
          return 0;
        }
      }
    }
    _session.execute(
      core.TransformProjectCommand('Import $formatName captions', (p) {
        var tl = p.timeline;
        var track = tl.tracks
            .where((t) => t.type == core.TrackType.caption)
            .firstOrNull;
        if (track == null) {
          var trackId = 'track-caption';
          var suffix = 2;
          while (tl.tracks.any((t) => t.id == trackId)) {
            trackId = 'track-caption-${suffix++}';
          }
          track = core.Track(
            id: trackId,
            type: core.TrackType.caption,
            name: 'Captions',
          );
          tl = tl.addTrack(track);
        }
        for (final clip in result.clips) {
          tl = tl.addClip(track.id, clip);
        }
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _selectedClipId = result.clips.first.id;
    _setStatus(
      'Imported ${result.clips.length} caption cue(s) from $formatName '
      '(manual captions, style "${captionStylePreset.name}"; '
      'undoable).',
    );
    notifyListeners();
    _refreshPreview();
    return result.clips.length;
  }

  /// Imports the `.srt` file at [path]. Unreadable files import
  /// nothing and [status] names the failure.
  Future<int> importSrtFile(String path) async {
    final String source;
    try {
      source = await readSrtFile(path);
    } on Object catch (e) {
      _setStatus('SRT import failed: $e. Nothing was imported.');
      notifyListeners();
      return 0;
    }
    return importSrt(source);
  }

  /// Picks an `.srt` file with the system picker (mobile) and
  /// imports it. False/0 when no picker exists on this platform —
  /// the sheet's path field and paste box cover desktop.
  Future<int> importSrtFromPicker() async {
    final bridge = nativeBridge;
    if (bridge == null) {
      _setStatus(
        'File picker is not available here; enter an .srt path '
        'or paste SRT text.',
      );
      notifyListeners();
      return 0;
    }
    final paths = await bridge.pickMedia(gallery: false);
    if (paths.isEmpty) return 0;
    return importSrtFile(paths.first);
  }

  /// Canonical SRT for the current caption track ('' when empty).
  String exportSrt() {
    final clips = clipsOfType(core.TrackType.caption);
    return clips.isEmpty ? '' : srtFromCaptionClips(clips);
  }

  /// Writes the caption track to the `.srt` file at [path].
  /// Returns false (and says why in [status]) when there are no
  /// captions or the write fails; no partial file is promoted.
  Future<bool> exportSrtFile(String path) async {
    final srt = exportSrt();
    if (srt.isEmpty) {
      _setStatus('No caption clips to export as SRT yet.');
      notifyListeners();
      return false;
    }
    try {
      final file = await writeSrtFile(path, srt);
      _setStatus(
        'Exported ${clipsOfType(core.TrackType.caption).length} '
        'caption cue(s) to ${file.path}.',
      );
      notifyListeners();
      return true;
    } on Object catch (e) {
      _setStatus('SRT export failed: $e');
      notifyListeners();
      return false;
    }
  }

  /// Imports the `.vtt` file at [path]. Unreadable files import
  /// nothing and [status] names the failure.
  Future<int> importWebVttFile(String path) async {
    final String source;
    try {
      source = await readSrtFile(path);
    } on Object catch (e) {
      _setStatus('WebVTT import failed: $e. Nothing was imported.');
      notifyListeners();
      return 0;
    }
    return importWebVtt(source);
  }

  /// Picks a `.vtt` file with the system picker (mobile) and
  /// imports it; path/paste cover desktop, like SRT.
  Future<int> importWebVttFromPicker() async {
    final bridge = nativeBridge;
    if (bridge == null) {
      _setStatus(
        'File picker is not available here; enter a .vtt path '
        'or paste WebVTT text.',
      );
      notifyListeners();
      return 0;
    }
    final paths = await bridge.pickMedia(gallery: false);
    if (paths.isEmpty) return 0;
    return importWebVttFile(paths.first);
  }

  /// WebVTT for the current caption track ('' when empty), styled
  /// from the current preset with cue ids/speakers kept.
  String exportWebVtt() {
    final clips = clipsOfType(core.TrackType.caption);
    return clips.isEmpty
        ? ''
        : webVttFromCaptionClips(clips, preset: captionStylePreset);
  }

  /// Writes the caption track to the `.vtt` file at [path].
  Future<bool> exportWebVttFile(String path) async {
    final vtt = exportWebVtt();
    if (vtt.isEmpty) {
      _setStatus('No caption clips to export as WebVTT yet.');
      notifyListeners();
      return false;
    }
    try {
      final file = await writeSrtFile(path, vtt);
      _setStatus(
        'Exported ${clipsOfType(core.TrackType.caption).length} '
        'caption cue(s) to ${file.path}.',
      );
      notifyListeners();
      return true;
    } on Object catch (e) {
      _setStatus('WebVTT export failed: $e');
      notifyListeners();
      return false;
    }
  }

  /// Adds an own sticker (word/symbol from the built-in catalogue,
  /// drawn with a bundled OFL font — no external sticker assets) at
  /// the playhead on the sticker track.
  core.Clip addStickerClip({
    required String stickerId,
    required String content,
    required String fontId,
    int colorArgb = 0xFFE8E277,
    double fontSizeFraction = 0.09,
    double textX = 0.35,
    double textY = 0.35,
    bool box = true,
    Duration duration = const Duration(seconds: 3),
  }) {
    return _addGeneratedClip(
      type: core.TrackType.sticker,
      trackName: 'Stickers',
      idPrefix: 'sticker',
      label: content,
      text: content,
      duration: duration,
      properties: {
        'stickerId': stickerId,
        'fontId': fontId,
        'fontSizeFraction': fontSizeFraction,
        'textX': textX,
        'textY': textY,
        'textColorArgb': colorArgb,
        'textBox': box,
      },
      status:
          'Sticker "$content" added at the playhead '
          '(own catalogue, bundled font; burned into export).',
    );
  }

  /// Adds an own SVG shape sticker (bundled geometric artwork,
  /// `assets/starter/stickers/<shapeId>.svg`) at the playhead. The
  /// preview paints the parsed SVG; export rasterises it in-app to
  /// a transparent PNG and composites it with FFmpeg `overlay` at
  /// the same position/size (see svg_sticker.dart, export_planner).
  core.Clip addShapeStickerClip({
    required String shapeId,
    double sizeFraction = 0.27,
    double x = 0.35,
    double y = 0.3,
    Duration duration = const Duration(seconds: 3),
  }) {
    return _addGeneratedClip(
      type: core.TrackType.sticker,
      trackName: 'Stickers',
      idPrefix: 'sticker',
      label: shapeId,
      duration: duration,
      properties: {
        'stickerId': 'shape-$shapeId',
        'stickerShapeId': shapeId,
        'stickerSizeFraction': sizeFraction,
        'textX': x,
        'textY': y,
      },
      status:
          'Shape sticker "$shapeId" added at the playhead '
          '(own SVG artwork; shown in preview, composited into export).',
    );
  }

  /// Adds an own animated sticker (declarative keyframed vector
  /// document, `assets/starter/stickers/anim-<animId>.json`) at the
  /// playhead. The preview paints the shared frame-at-time
  /// evaluation at the playhead; export rasterises one transparent
  /// PNG per export frame from the same math and composites it
  /// with FFmpeg `overlay` (see animated_sticker.dart,
  /// export_planner). [loopMode] overrides the sticker's default
  /// loop behaviour for this clip.
  core.Clip addAnimatedStickerClip({
    required String animId,
    required String label,
    AnimStickerLoopMode? loopMode,
    double sizeFraction = 0.27,
    double x = 0.35,
    double y = 0.3,
    Duration duration = const Duration(seconds: 3),
  }) {
    // Bundled ids plus installed-pack ids (slice D): the clip
    // records the id; preview/export resolve it through
    // loadAnimatedSticker and refuse by name if it cannot load,
    // so an unknown id is never silently dropped. Only the id
    // shape is gated here (no path traversal into pack storage).
    if (!RegExp(r'^[a-z0-9][a-z0-9-]*$').hasMatch(animId)) {
      throw ArgumentError.value(
        animId,
        'animId',
        'not a valid animated sticker id',
      );
    }
    return _addGeneratedClip(
      type: core.TrackType.sticker,
      trackName: 'Stickers',
      idPrefix: 'sticker',
      label: label,
      duration: duration,
      properties: {
        'stickerId': 'anim-$animId',
        'stickerAnimId': animId,
        if (loopMode != null) 'stickerAnimLoop': loopMode.name,
        'stickerSizeFraction': sizeFraction,
        'textX': x,
        'textY': y,
      },
      status:
          'Animated sticker "$label" added at the playhead '
          '(own animated artwork; animates in preview, '
          'composited frame-by-frame into export).',
    );
  }

  /// Loop mode recorded on animated-sticker clip [clipId], or null
  /// when the clip uses the sticker document's default (or is not
  /// an animated sticker).
  AnimStickerLoopMode? animatedStickerLoopOf(String clipId) {
    final located = project.timeline.locateClip(clipId);
    if (located == null) return null;
    return AnimStickerLoopMode.tryParse(
      located.$2.properties['stickerAnimLoop'],
    );
  }

  /// Sets the loop mode of animated-sticker clip [clipId] (one
  /// undoable command). Preview and export read the same property.
  void setAnimatedStickerLoop(String clipId, AnimStickerLoopMode mode) {
    final located = project.timeline.locateClip(clipId);
    if (located == null || located.$2.properties['stickerAnimId'] is! String) {
      _setStatus('Select an animated sticker clip to change its loop mode.');
      notifyListeners();
      return;
    }
    updateClip(
      clipId,
      properties: {'stickerAnimLoop': mode.name},
      commandLabel: 'Animated sticker loop',
      status:
          'Animated sticker "${located.$2.label}" loop: '
          '${mode.label} (undoable; preview and export share it).',
    );
  }

  /// Adds a timed effect-range clip at the playhead. [effect] is
  /// `blur` / `denoise` (with [strength]) or a render filter preset
  /// name (vivid/warm/cool/mono/faded/dramatic). Export applies it
  /// to the whole frame for the clip's range via timeline-enabled
  /// LGPL filters; the preview stage lists the layer.
  core.Clip addEffectClip({
    required String effect,
    double strength = 6,
    Duration duration = const Duration(seconds: 3),
  }) {
    return _addGeneratedClip(
      type: core.TrackType.effect,
      trackName: 'Effects',
      idPrefix: 'effect',
      label: effect,
      duration: duration,
      properties: {'effect': effect, 'effectStrength': strength},
      status:
          'Effect "$effect" added at the playhead for '
          '${duration.inSeconds}s (applied in export and in the '
          'shader preview over the whole frame where the '
          'whole-frame pass runs; denoise is a labelled '
          'bilateral approximation of export nlmeans).',
    );
  }

  /// Layer animation (in/out/combo) on the selected clip, one
  /// undoable command. Applies to every layer type; the sheet
  /// disables presets a layer cannot honour (rotation on
  /// drawtext, visual-only on audio).
  void setSelectedLayerAnimation(LayerAnimationSet set) {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip first, then set its animation.');
      notifyListeners();
      return;
    }
    updateClip(
      clip.id,
      properties: layerAnimationProperties(set),
      commandLabel: 'Layer animation',
      status: set.isActive
          ? 'Animation on "${clip.label}": '
                '${describeLayerAnimation(set)} (preview and export '
                'share the same formulas).'
          : 'Animation cleared on "${clip.label}".',
    );
  }

  /// Effect-library stack on the selected clip.
  List<AppliedLibraryEffect> get selectedLibraryEffects =>
      libraryEffectsForClipOrEmpty(selectedClip);

  /// Adds/replaces one library effect on the selected clip
  /// (same id replaces strength, order kept), undoable.
  void setSelectedLibraryEffect(String id, double strength) {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip first, then apply an effect.');
      notifyListeners();
      return;
    }
    final preset = libraryEffectById(id);
    if (preset == null) return;
    final stack = [...libraryEffectsForClipOrEmpty(clip)];
    final index = stack.indexWhere((e) => e.id == id);
    final applied = AppliedLibraryEffect(id: id, strength: strength);
    if (index >= 0) {
      stack[index] = applied;
    } else {
      stack.add(applied);
    }
    updateClip(
      clip.id,
      properties: libraryEffectsProperties(stack),
      commandLabel: 'Library effect',
      status:
          '${preset.label} ${(strength * 100).round()}% on '
          '"${clip.label}" (${stack.length} effect(s) stacked; '
          'preview and export share the fragment).',
    );
  }

  /// Removes one library effect (or all when [id] is null)
  /// from the selected clip, undoable.
  void removeSelectedLibraryEffect([String? id]) {
    final clip = selectedClip;
    if (clip == null) return;
    final stack = [
      for (final e in libraryEffectsForClipOrEmpty(clip))
        if (id != null && e.id != id) e,
    ];
    updateClip(
      clip.id,
      properties: libraryEffectsProperties(stack),
      commandLabel: 'Library effect',
      status: id == null
          ? 'Library effects cleared on "${clip.label}".'
          : '${libraryEffectById(id)?.label ?? id} removed from '
                '"${clip.label}".',
    );
  }

  /// Adds a timed effect-range clip carrying a library effect
  /// stack at the playhead (whole frame for its range).
  core.Clip addLibraryEffectRangeClip({
    required String id,
    double strength = 0.7,
    Duration duration = const Duration(seconds: 3),
  }) {
    final preset = libraryEffectById(id);
    return _addGeneratedClip(
      type: core.TrackType.effect,
      trackName: 'Effects',
      idPrefix: 'effect',
      label: preset?.label ?? id,
      duration: duration,
      properties: {
        'effect': 'library',
        libraryEffectsProperty: [
          AppliedLibraryEffect(id: id, strength: strength).toJson(),
        ],
      },
      status:
          '${preset?.label ?? id} range added at the playhead for '
          '${duration.inSeconds}s (whole frame in export; preview '
          'graph still at the playhead).',
    );
  }

  /// Adds an adjustment-layer clip at the playhead on the
  /// Adjustment track (created on first use, appended on top so
  /// it grades every track below it; later tracks added above it
  /// are not graded by it, matching export track order). The
  /// layer starts from the selected clip's grade when that is
  /// non-identity (grade once, apply over a range), else the
  /// own starter grade. One undoable command; selects the layer
  /// so the Filters sheet immediately edits its grade/opacity.
  core.Clip addAdjustmentLayerClip({
    Duration duration = const Duration(seconds: 3),
    ColourGradeNode? grade,
  }) {
    final selected = selectedClip;
    final initialGrade =
        grade ??
        (selected != null && !isAdjustmentClip(selected)
            ? (colourGradeFor(selected).isIdentity
                  ? starterAdjustmentGrade()
                  : colourGradeFor(selected))
            : starterAdjustmentGrade());
    final clipId = _toolClipId('adjustment');
    late core.Clip created;
    _session.execute(
      core.TransformProjectCommand('Add adjustment layer', (p) {
        var tl = p.timeline;
        var track = tl.tracks
            .where(
              (t) => t.type == core.TrackType.effect && t.name == 'Adjustment',
            )
            .firstOrNull;
        if (track == null) {
          var trackId = 'track-adjustment';
          var suffix = 2;
          while (tl.tracks.any((t) => t.id == trackId)) {
            trackId = 'track-adjustment-${suffix++}';
          }
          track = core.Track(
            id: trackId,
            type: core.TrackType.effect,
            name: 'Adjustment',
          );
          tl = tl.addTrack(track);
        }
        created = core.Clip(
          id: clipId,
          start: _placementStart(track, _playhead, duration),
          duration: duration,
          label: 'Adjustment layer',
          properties: {
            adjustmentLayerProperty: AdjustmentLayerSettings(
              grade: initialGrade,
            ).toJson(),
          },
        );
        tl = tl.addClip(track.id, created);
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _selectedClipId = clipId;
    _setStatus(
      'Adjustment layer added at the playhead for '
      '${duration.inSeconds}s (grades every track below it; '
      'edit its grade, opacity and range in Filters > Layers).',
    );
    notifyListeners();
    _refreshPreview();
    return created;
  }

  /// Opacity / enabled for the selected adjustment layer, one
  /// undoable command. No-op with an honest status when the
  /// selection is not an adjustment clip.
  void setSelectedAdjustmentLayer({double? opacity, bool? enabled}) {
    final clip = selectedClip;
    final settings = selectedAdjustmentLayer;
    if (clip == null || settings == null) {
      _setStatus('Select an adjustment layer first (Filters > Layers).');
      notifyListeners();
      return;
    }
    final next = settings.copyWith(
      opacity: opacity?.clamp(0.0, 1.0).toDouble(),
      enabled: enabled,
    );
    updateClip(
      clip.id,
      properties: {adjustmentLayerProperty: next.toJson()},
      commandLabel: 'Adjustment layer',
      status:
          'Adjustment layer "${clip.label}": '
          '${next.enabled ? 'enabled' : 'disabled'}, opacity '
          '${(next.opacity * 100).round()}% (preview and export '
          'share the layer).',
    );
  }

  /// Undoable edit of one clip: [text] replaces its text (when
  /// non-null), [properties] entries merge (a null value removes the
  /// key), [baseValues] merge into keyframe base values.
  void updateClip(
    String clipId, {
    String? text,
    String? label,
    Map<String, Object?> properties = const {},
    Map<core.KeyframeProperty, double> baseValues = const {},
    required String commandLabel,
    required String status,
  }) {
    _session.execute(
      core.TransformProjectCommand(commandLabel, (p) {
        final located = p.timeline.locateClip(clipId);
        if (located == null) return p;
        final (track, current) = located;
        final nextProperties = {...current.properties};
        for (final entry in properties.entries) {
          if (entry.value == null) {
            nextProperties.remove(entry.key);
          } else {
            nextProperties[entry.key] = entry.value;
          }
        }
        final updated = current.copyWith(
          text: text ?? current.text,
          label: label ?? current.label,
          properties: nextProperties,
          baseValues: {...current.baseValues, ...baseValues},
        );
        final tl = core.Timeline(
          tracks: [
            for (final t in p.timeline.tracks)
              if (t.id == track.id)
                t.copyWith(
                  clips: [
                    for (final c in t.clips) c.id == clipId ? updated : c,
                  ],
                )
              else
                t,
          ],
          transitions: p.timeline.transitions,
          markers: p.timeline.markers,
        );
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _setStatus(status);
    notifyListeners();
    _refreshPreview();
  }

  /// Volume (linear gain 0..4, UI uses 0..2) on the selected clip.
  /// Reaches export through the render graph AudioNode (base clips)
  /// and the audio mix chain (audio/overlay clips).
  void setSelectedVolume(double volume) {
    final clip = selectedClip;
    if (clip == null) return;
    updateClip(
      clip.id,
      baseValues: {
        core.KeyframeProperty.volume: volume.clamp(0.0, 4.0).toDouble(),
      },
      commandLabel: 'Set volume',
      status:
          'Volume ${volume.toStringAsFixed(2)}x on "${clip.label}" '
          '(applied in the export mix).',
    );
  }

  /// Audio fade in/out (ms) on the selected clip; 0 clears a fade.
  void setSelectedAudioFades({int? fadeInMs, int? fadeOutMs}) {
    final clip = selectedClip;
    if (clip == null) return;
    updateClip(
      clip.id,
      properties: {
        if (fadeInMs != null) 'fadeInMs': fadeInMs <= 0 ? null : fadeInMs,
        if (fadeOutMs != null) 'fadeOutMs': fadeOutMs <= 0 ? null : fadeOutMs,
      },
      commandLabel: 'Set audio fades',
      status:
          'Audio fades updated on "${clip.label}" '
          '(applied in the export mix).',
    );
  }

  // --- N4e audio depth: EQ / noise / voice fx / ducking / fades ---
  //
  // Every setter is one undoable command writing the clip
  // properties audio_fx.dart compiles identically for the preview
  // mix and the export filtergraph.

  /// Fade curve on the selected clip: `tri` (linear) or `qsin`
  /// (smooth). Applies to both fades; preview gain maths and
  /// export afade use the same curve.
  void setSelectedFadeCurve(String curve) {
    final clip = selectedClip;
    if (clip == null) return;
    final normalised = curve == 'qsin' ? 'qsin' : 'tri';
    updateClip(
      clip.id,
      properties: {'fadeCurve': normalised == 'tri' ? null : normalised},
      commandLabel: 'Set fade curve',
      status:
          'Fade curve ${normalised == 'qsin' ? 'smooth' : 'linear'} '
          'on "${clip.label}" (preview and export).',
    );
  }

  /// Crossfades the selected clip into the next clip on its track:
  /// fade-out here + fade-in there, one undoable command. The
  /// clips keep their positions (overlap them on the timeline for
  /// a true overlap crossfade in the mix).
  bool crossfadeSelectedWithNext({int durationMs = 1000}) {
    final clip = selectedClip;
    if (clip == null) return false;
    final track = trackOfClip(clip.id);
    if (track == null) return false;
    final sorted = [...track.clips]..sort((a, b) => a.start.compareTo(b.start));
    final index = sorted.indexWhere((c) => c.id == clip.id);
    if (index < 0 || index + 1 >= sorted.length) {
      _setStatus(
        'No next clip on this track to crossfade "${clip.label}" into.',
      );
      notifyListeners();
      return false;
    }
    final next = sorted[index + 1];
    final capMs = [
      clip.duration.inMilliseconds,
      next.duration.inMilliseconds,
      durationMs,
    ].reduce((a, b) => a < b ? a : b);
    if (capMs <= 0) return false;
    _session.execute(
      core.TransformProjectCommand('Crossfade clips', (p) {
        var next0 = _withClip(p, clip.id, (c) {
          return c.copyWith(properties: {...c.properties, 'fadeOutMs': capMs});
        });
        next0 = _withClip(next0, next.id, (c) {
          return c.copyWith(properties: {...c.properties, 'fadeInMs': capMs});
        });
        return next0.touched(_clock());
      }),
    );
    _setStatus(
      'Crossfade ${capMs}ms: "${clip.label}" fades out as '
      '"${next.label}" fades in (undoable).',
    );
    notifyListeners();
    _refreshPreview();
    return true;
  }

  /// 3-band EQ gains (dB, -12..+12; 0 clears a band).
  void setSelectedEq({double? lowDb, double? midDb, double? highDb}) {
    final clip = selectedClip;
    if (clip == null) return;
    double? stored(double? v) =>
        v == null ? null : (v.clamp(-12.0, 12.0).toDouble());
    updateClip(
      clip.id,
      properties: {
        if (lowDb != null) 'eqLowDb': stored(lowDb) == 0 ? null : stored(lowDb),
        if (midDb != null) 'eqMidDb': stored(midDb) == 0 ? null : stored(midDb),
        if (highDb != null)
          'eqHighDb': stored(highDb) == 0 ? null : stored(highDb),
      },
      commandLabel: 'Set EQ',
      status:
          'EQ updated on "${clip.label}" '
          '(100Hz/1kHz/8kHz, preview and export).',
    );
  }

  /// Noise-reduction strength 0..1 (afftdn; 0 clears).
  void setSelectedNoiseReduction(double strength) {
    final clip = selectedClip;
    if (clip == null) return;
    final clamped = strength.clamp(0.0, 1.0).toDouble();
    updateClip(
      clip.id,
      properties: {'noiseReduction': clamped <= 0 ? null : clamped},
      commandLabel: 'Set noise reduction',
      status:
          'Noise reduction ${(clamped * 100).round()}% on '
          '"${clip.label}" (afftdn, preview and export).',
    );
  }

  /// Own voice-effect preset id (see voiceFxPresets) or null.
  void setSelectedVoiceFx(String? presetId) {
    final clip = selectedClip;
    if (clip == null) return;
    if (presetId != null && voiceFxPresetById(presetId) == null) {
      _setStatus('Unknown voice effect "$presetId"; nothing changed.');
      notifyListeners();
      return;
    }
    updateClip(
      clip.id,
      properties: {'voiceFx': presetId},
      commandLabel: 'Set voice effect',
      status: presetId == null
          ? 'Voice effect cleared on "${clip.label}".'
          : 'Voice effect ${voiceFxPresetById(presetId)!.label} on '
                '"${clip.label}" (preview and export).',
    );
  }

  /// Ducking amount (dB, 0..24; 0 clears): this clip is
  /// sidechain-compressed under the other audible audio
  /// (voiceover / talking clip) in preview and export.
  void setSelectedDucking(double amountDb) {
    final clip = selectedClip;
    if (clip == null) return;
    final clamped = amountDb.clamp(0.0, 24.0).toDouble();
    updateClip(
      clip.id,
      properties: {'duckAmountDb': clamped <= 0 ? null : clamped},
      commandLabel: 'Set ducking',
      status: clamped <= 0
          ? 'Ducking off on "${clip.label}".'
          : 'Ducking ${clamped.toStringAsFixed(0)}dB on "${clip.label}": '
                'it dips under voice/other audio (sidechain, '
                'preview and export).',
    );
  }

  /// Audio role: `voice` (never ducked, drives ducking), `music`
  /// (label), or null. Voiceover clips are placed as `voice`.
  void setSelectedAudioRole(String? role) {
    final clip = selectedClip;
    if (clip == null) return;
    final normalised = (role == 'voice' || role == 'music') ? role : null;
    updateClip(
      clip.id,
      properties: {'audioRole': normalised},
      commandLabel: 'Set audio role',
      status: normalised == null
          ? 'Audio role cleared on "${clip.label}".'
          : '"${clip.label}" marked as $normalised'
                '${normalised == 'voice' ? ' (never ducked; other clips duck under it)' : ''}.',
    );
  }

  /// Clears EQ, noise reduction, voice effect and ducking on the
  /// selected clip (volume/fades/role stay), one undoable command.
  void resetSelectedAudioFx() {
    final clip = selectedClip;
    if (clip == null) return;
    updateClip(
      clip.id,
      properties: const {
        'eqLowDb': null,
        'eqMidDb': null,
        'eqHighDb': null,
        'noiseReduction': null,
        'voiceFx': null,
        'duckAmountDb': null,
      },
      commandLabel: 'Reset audio effects',
      status: 'Audio effects reset on "${clip.label}".',
    );
  }

  // --- Audio-depth-2 loudness + extract ------------------------------
  //
  // Loudness: target first, then a real loudnorm analysis pass
  // stores the measured gain; the shared chain applies it as
  // volume=<gain>dB in preview mix and export alike. Changing a
  // target clears the old measurement (it no longer describes the
  // target), and an unmeasured target applies nothing + warns in
  // both planners.

  bool _measuringLoudness = false;

  /// True while a loudnorm analysis pass is running.
  bool get measuringLoudness => _measuringLoudness;

  /// Sets/clears the selected clip's loudness target (LUFS).
  /// One undoable command; clears any previous measurement.
  void setSelectedLoudnessTarget(double? targetLufs) {
    final clip = selectedClip;
    if (clip == null) return;
    updateClip(
      clip.id,
      properties: {
        'loudnessTargetLufs': targetLufs,
        'loudnessMeasuredLufs': null,
        'loudnessTruePeakDb': null,
        'loudnessGainDb': null,
      },
      commandLabel: 'Set loudness target',
      status: targetLufs == null
          ? 'Loudness normalisation off on "${clip.label}".'
          : 'Loudness target ${targetLufs.toStringAsFixed(0)} LUFS on '
                '"${clip.label}" — measure it to apply the exact gain '
                '(preview and export).',
    );
  }

  /// Measures the selected clip's played window with loudnorm and
  /// stores the exact gain (undoable). Returns false with the
  /// reason in [status] when there is nothing measurable.
  Future<bool> measureSelectedLoudness() async {
    final clip = selectedClip;
    if (clip == null) return false;
    final target = clipLoudnessTargetLufs(clip);
    if (target == null) {
      _setStatus(
        'Pick a loudness target for "${clip.label}" first, then measure.',
      );
      notifyListeners();
      return false;
    }
    final asset = clip.mediaId == null ? null : _bin[clip.mediaId];
    if (asset == null || !asset.probe.hasAudio) {
      _setStatus('"${clip.label}" has no audio in the media bin to measure.');
      notifyListeners();
      return false;
    }
    _measuringLoudness = true;
    notifyListeners();
    try {
      final capture = await gateway.runFfmpegCapture(
        loudnormMeasureArgs(
          asset.uri,
          start: clip.sourceIn,
          duration: clip.freezeFrame ? clip.duration : clip.sourceDuration,
          targetLufs: target,
        ),
      );
      final measurement = capture.exitCode == 0
          ? parseLoudnormMeasurement(capture.stderr)
          : null;
      if (measurement == null) {
        _setStatus(
          'Loudness measurement failed for "${clip.label}" '
          '(silent or undecodable audio); no gain applied.',
        );
        return false;
      }
      final gain = measurement.gainDbFor(target);
      updateClip(
        clip.id,
        properties: {
          'loudnessMeasuredLufs': measurement.integratedLufs,
          'loudnessTruePeakDb': measurement.truePeakDb,
          'loudnessGainDb': gain,
        },
        commandLabel: 'Measure loudness',
        status:
            '"${clip.label}" measured '
            '${measurement.integratedLufs.toStringAsFixed(1)} LUFS '
            '(true peak ${measurement.truePeakDb.toStringAsFixed(1)} dBTP); '
            'applying ${gain >= 0 ? '+' : ''}${gain.toStringAsFixed(1)} dB '
            'toward ${target.toStringAsFixed(0)} LUFS in preview and export.',
      );
      return true;
    } on MediaGatewayException catch (e) {
      _setStatus('Loudness measurement failed: ${e.message}');
      return false;
    } finally {
      _measuringLoudness = false;
      notifyListeners();
    }
  }

  /// Sets/clears the whole-project loudness target (LUFS), stored
  /// in project properties; one undoable command.
  void setProjectLoudnessTarget(double? targetLufs) {
    _session.execute(
      core.TransformProjectCommand('Set project loudness target', (p) {
        final properties = {...p.properties};
        if (targetLufs == null) {
          properties.remove('loudnessTargetLufs');
        } else {
          properties['loudnessTargetLufs'] = targetLufs;
        }
        properties.remove('loudnessMeasuredLufs');
        properties.remove('loudnessTruePeakDb');
        properties.remove('loudnessGainDb');
        return p.copyWith(properties: properties).touched(_clock());
      }),
    );
    _setStatus(
      targetLufs == null
          ? 'Project loudness normalisation off.'
          : 'Project loudness target ${targetLufs.toStringAsFixed(0)} LUFS '
                '— measure the mix to apply the exact final-mix gain.',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Measures the whole audible mix (rendered with the preview
  /// planner, so the measurement describes what preview/export
  /// play) and stores the project gain (undoable).
  Future<bool> measureProjectLoudness() async {
    final target = projectLoudnessTargetLufs(project);
    if (target == null) {
      _setStatus('Pick a project loudness target first, then measure.');
      notifyListeners();
      return false;
    }
    final mixPath =
        '${Directory.systemTemp.path}/tongcut-loudness-mix-'
        '${_clock().microsecondsSinceEpoch}.wav';
    final plan = planPreviewAudio(
      project: project,
      bin: _bin,
      from: Duration.zero,
      outputPath: mixPath,
    );
    if (plan.isSilent) {
      _setStatus('Nothing audible to measure for project loudness.');
      notifyListeners();
      return false;
    }
    _measuringLoudness = true;
    notifyListeners();
    try {
      final code = await gateway
          .runExport(plan.args, totalDuration: plan.duration)
          .done;
      if (code != 0) {
        _setStatus('Project loudness mix render failed (exit $code).');
        return false;
      }
      final capture = await gateway.runFfmpegCapture(
        loudnormMeasureArgs(mixPath, targetLufs: target),
      );
      final measurement = capture.exitCode == 0
          ? parseLoudnormMeasurement(capture.stderr)
          : null;
      if (measurement == null) {
        _setStatus(
          'Project loudness measurement failed (silent mix?); '
          'no gain applied.',
        );
        return false;
      }
      final gain = measurement.gainDbFor(target);
      _session.execute(
        core.TransformProjectCommand('Measure project loudness', (p) {
          return p
              .copyWith(
                properties: {
                  ...p.properties,
                  'loudnessMeasuredLufs': measurement.integratedLufs,
                  'loudnessTruePeakDb': measurement.truePeakDb,
                  'loudnessGainDb': gain,
                },
              )
              .touched(_clock());
        }),
      );
      _setStatus(
        'Project mix measured '
        '${measurement.integratedLufs.toStringAsFixed(1)} LUFS '
        '(true peak ${measurement.truePeakDb.toStringAsFixed(1)} dBTP); '
        'applying ${gain >= 0 ? '+' : ''}${gain.toStringAsFixed(1)} dB '
        'on the final mix in preview and export.',
      );
      notifyListeners();
      _refreshPreview();
      return true;
    } on MediaGatewayException catch (e) {
      _setStatus('Project loudness measurement failed: ${e.message}');
      return false;
    } finally {
      _measuringLoudness = false;
      notifyListeners();
      final mix = File(mixPath);
      if (mix.existsSync()) {
        try {
          mix.deleteSync();
        } on FileSystemException {
          // Temp cleanup only; a leftover mix file is harmless.
        }
      }
    }
  }

  bool _extractingAudio = false;

  /// True while an audio extraction render is running.
  bool get extractingAudio => _extractingAudio;

  /// Extracts the selected (video) clip's audio to a WAV file at
  /// [outputPath] — the exact played window, speed/reverse
  /// honoured, volume/fades/EQ not baked in. Returns the path or
  /// null with the reason in [status].
  Future<String?> extractSelectedAudioToFile(String outputPath) async {
    final clip = selectedClip;
    if (clip == null) return null;
    final asset = clip.mediaId == null ? null : _bin[clip.mediaId];
    if (asset == null || !asset.probe.hasAudio) {
      _setStatus('"${clip.label}" has no audio stream to extract.');
      notifyListeners();
      return null;
    }
    if (clip.freezeFrame) {
      _setStatus(
        '"${clip.label}" is a freeze frame (silent); nothing to extract.',
      );
      notifyListeners();
      return null;
    }
    _extractingAudio = true;
    notifyListeners();
    try {
      final tempPath = '$outputPath.part.wav';
      await File(outputPath).parent.create(recursive: true);
      final code = await gateway
          .runExport(
            extractAudioArgs(
              source: asset.uri,
              outputWav: tempPath,
              sourceIn: clip.sourceIn,
              sourceDuration:
                  speedCurveForClip(clip)?.sourceSpan ?? clip.sourceDuration,
              speed: clip.speed,
              reversed: clip.reversed,
              speedCurve: speedCurveForClip(clip),
            ),
            totalDuration: clip.duration,
          )
          .done;
      final temp = File(tempPath);
      if (code != 0 || !temp.existsSync() || temp.lengthSync() == 0) {
        if (temp.existsSync()) temp.deleteSync();
        _setStatus(
          'Audio extraction failed for "${clip.label}" (exit $code); '
          'nothing was written.',
        );
        return null;
      }
      await temp.rename(outputPath);
      _setStatus(
        'Extracted audio from "${clip.label}" to $outputPath '
        '(played window; volume/fades/EQ not baked in).',
      );
      return outputPath;
    } on MediaGatewayException catch (e) {
      _setStatus('Audio extraction failed: ${e.message}');
      return null;
    } finally {
      _extractingAudio = false;
      notifyListeners();
    }
  }

  /// Extracts the selected clip's audio onto the audio track at
  /// the clip's timeline position (same start/duration, inheriting
  /// its editable volume/fades/EQ/ducking/loudness properties) and
  /// mutes the original clip's own audio so it is not doubled —
  /// all one undoable command. The WAV lands beside the drafts
  /// cache / temp extracts dir and joins the media bin.
  Future<bool> extractSelectedAudioToTrack() async {
    final clip = selectedClip;
    if (clip == null) return false;
    final track = trackOfClip(clip.id);
    if (track?.type == core.TrackType.audio) {
      _setStatus(
        '"${clip.label}" is already an audio clip; extract applies '
        'to video clips.',
      );
      notifyListeners();
      return false;
    }
    final dir = Directory(
      '${(waveformCacheDir ?? Directory.systemTemp).path}/extracts',
    );
    await dir.create(recursive: true);
    final outputPath =
        '${dir.path}/extract-${clip.id}-${_clock().microsecondsSinceEpoch}.wav';
    final written = await extractSelectedAudioToFile(outputPath);
    if (written == null) return false;
    // Probe the extracted WAV so the bin asset is real.
    final media.ProbedMediaAsset asset;
    try {
      final json = await gateway.probeJson(written);
      var freshId = 'media-${++_mediaCounter}';
      while (_bin.containsKey(freshId) || project.mediaById(freshId) != null) {
        freshId = 'media-${++_mediaCounter}';
      }
      asset = media.FfprobeParser.parseAsset(
        json,
        id: freshId,
        uri: written,
        importedAt: _clock().toUtc(),
      );
    } on Object catch (e) {
      _setStatus('Extracted audio could not be probed: $e');
      notifyListeners();
      return false;
    }
    if (!asset.probe.hasAudio) {
      _setStatus('Extracted file has no audio stream; nothing placed.');
      notifyListeners();
      return false;
    }
    _bin[asset.id] = asset;
    _ensureWaveform(asset);
    final audioProps = <String, Object?>{
      for (final key in const [
        'fadeInMs',
        'fadeOutMs',
        'fadeCurve',
        'eqLowDb',
        'eqMidDb',
        'eqHighDb',
        'noiseReduction',
        'voiceFx',
        'duckAmountDb',
        'audioRole',
        'loudnessTargetLufs',
        'loudnessMeasuredLufs',
        'loudnessTruePeakDb',
        'loudnessGainDb',
      ])
        if (clip.properties[key] != null) key: clip.properties[key],
      'extractedFromClipId': clip.id,
    };
    final newClipId = _toolClipId('extract');
    final coreAsset = core.MediaAsset.fromJson(asset.toCoreMediaJson());
    var placedStart = clip.start;
    _session.execute(
      core.TransformProjectCommand('Extract audio', (p) {
        var next = p.mediaById(asset.id) == null ? p.addMedia(coreAsset) : p;
        var tl = next.timeline;
        var audioTrack = tl.tracks
            .where((t) => t.type == core.TrackType.audio)
            .firstOrNull;
        if (audioTrack == null) {
          audioTrack = core.Track(
            id: 'track-audio',
            type: core.TrackType.audio,
            name: 'Audio',
          );
          tl = tl.addTrack(audioTrack);
        }
        placedStart = _placementStart(audioTrack, clip.start, clip.duration);
        tl = tl.addClip(
          audioTrack.id,
          core.Clip(
            id: newClipId,
            start: placedStart,
            duration: clip.duration,
            mediaId: asset.id,
            label: '${clip.label} (audio)',
            baseValues: {
              core.KeyframeProperty.volume:
                  clip.baseValues[core.KeyframeProperty.volume] ?? 1.0,
            },
            properties: audioProps,
          ),
        );
        // Mute the original's own audio so it is not doubled; the
        // extracted clip carries the editable audio properties.
        final located = tl.locateClip(clip.id);
        if (located != null) {
          final (ownerTrack, current) = located;
          tl = core.Timeline(
            tracks: [
              for (final t in tl.tracks)
                if (t.id == ownerTrack.id)
                  t.copyWith(
                    clips: [
                      for (final c in t.clips)
                        c.id == clip.id
                            ? current.copyWith(
                                baseValues: {
                                  ...current.baseValues,
                                  core.KeyframeProperty.volume: 0,
                                },
                              )
                            : c,
                    ],
                  )
                else
                  t,
            ],
            transitions: tl.transitions,
            markers: tl.markers,
          );
        }
        return next.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _selectedClipId = newClipId;
    _setStatus(
      'Extracted "${clip.label}" audio to the audio track at '
      '${_formatDuration(placedStart)}; the original clip is muted '
      'so audio is not doubled (undo restores both).',
    );
    notifyListeners();
    _refreshPreview();
    return true;
  }

  // --- N4e voiceover recording -------------------------------------
  //
  // Real mic capture where the platform build carries it
  // (Android/iOS/macOS); elsewhere the recorder refuses honestly
  // and the status line says why plus the import alternative.

  /// Starts recording a voiceover at the playhead. Returns false
  /// (with the reason in [status]) when recording is unavailable
  /// or permission is denied — nothing is faked.
  Future<bool> startVoiceover() async {
    if (_recordingVoiceover) return true;
    try {
      await voiceRecorder.start();
    } on VoiceRecorderException catch (e) {
      _setStatus(e.message);
      notifyListeners();
      return false;
    }
    _recordingVoiceover = true;
    _setStatus(
      'Recording voiceover via ${voiceRecorder.label} — '
      'tap Stop to place it at the playhead.',
    );
    notifyListeners();
    return true;
  }

  /// Stops recording, probes the file and places it on the audio
  /// track at the playhead as a `voice` clip (one undoable
  /// command), so ducking/EQ/fades apply immediately.
  Future<bool> stopVoiceover() async {
    if (!_recordingVoiceover) return false;
    _recordingVoiceover = false;
    final VoiceRecording recording;
    try {
      recording = await voiceRecorder.stop();
    } on VoiceRecorderException catch (e) {
      _setStatus(e.message);
      notifyListeners();
      return false;
    }
    notifyListeners();
    return _placeVoiceover(recording);
  }

  /// Discards an in-progress voiceover recording.
  Future<void> cancelVoiceover() async {
    if (!_recordingVoiceover) return;
    _recordingVoiceover = false;
    await voiceRecorder.cancel();
    _setStatus('Voiceover recording discarded.');
    notifyListeners();
  }

  Future<bool> _placeVoiceover(VoiceRecording recording) async {
    _busy = true;
    notifyListeners();
    try {
      final json = await gateway.probeJson(recording.path);
      final id = 'media-${++_mediaCounter}';
      final asset = media.FfprobeParser.parseAsset(
        json,
        id: id,
        uri: recording.path,
        importedAt: _clock().toUtc(),
      );
      if (!asset.probe.hasAudio) {
        _setStatus('Voiceover file has no audio stream; nothing was added.');
        return false;
      }
      _bin[id] = asset;
      _ensureWaveform(asset);
      final duration =
          asset.duration ?? recording.duration ?? const Duration(seconds: 3);
      final clipId = 'clip-${++_clipCounter}';
      final coreAsset = core.MediaAsset.fromJson(asset.toCoreMediaJson());
      final playhead = _playhead;
      late Duration placedStart;
      _session.execute(
        core.TransformProjectCommand('Add voiceover', (p) {
          var next = p.mediaById(asset.id) == null ? p.addMedia(coreAsset) : p;
          var tl = next.timeline;
          var track = tl.tracks
              .where((t) => t.type == core.TrackType.audio)
              .firstOrNull;
          if (track == null) {
            track = core.Track(
              id: 'track-audio',
              type: core.TrackType.audio,
              name: 'Audio',
            );
            tl = tl.addTrack(track);
          }
          placedStart = _placementStart(track, playhead, duration);
          tl = tl.addClip(
            track.id,
            core.Clip(
              id: clipId,
              start: placedStart,
              duration: duration,
              mediaId: asset.id,
              label: 'Voiceover',
              properties: const {'voiceover': true, 'audioRole': 'voice'},
            ),
          );
          return next.copyWith(timeline: tl).touched(_clock());
        }),
      );
      _selectedClipId = clipId;
      _setStatus(
        'Voiceover (${_formatDuration(duration)}) placed at '
        '${_formatDuration(placedStart)} as a voice clip — '
        'duck music under it from the Audio sheet.',
      );
      return true;
    } on media.ProbeException catch (e) {
      _setStatus('Voiceover import failed: ${e.message}');
      return false;
    } on MediaGatewayException catch (e) {
      _setStatus('Voiceover import failed: ${e.message}');
      return false;
    } finally {
      _busy = false;
      notifyListeners();
      _refreshPreview();
    }
  }

  /// Per-clip blur/denoise on the selected clip (0 clears). Both
  /// ride the shared preview/export render graph (gblur/nlmeans).
  void setSelectedEffectParams({double? blurSigma, double? denoise}) {
    final clip = selectedClip;
    if (clip == null) return;
    updateClip(
      clip.id,
      properties: {
        if (blurSigma != null) 'blurSigma': blurSigma <= 0 ? null : blurSigma,
        if (denoise != null) 'denoise': denoise <= 0 ? null : denoise,
      },
      commandLabel: 'Apply effect',
      status:
          'Effect updated on "${clip.label}" '
          '(preview and export share the render graph).',
    );
  }

  // --- N4d track effects: mask/chroma/blend/PiP/stabilize ---------
  //
  // Settings live in clip properties (see track_effects.dart) and
  // are written as one undoable command. Export compiles them into
  // the filtergraph; the shader preview applies base-clip
  // mask/chroma (despill previews as a labelled FFmpeg graph
  // still), and the stage outlines overlay blend/PiP/stabilize.

  /// Track effects saved on [clip], identity when none or
  /// unreadable (fail closed in the editor; export refuses
  /// unreadable effect data instead of dropping it).
  ClipTrackEffects trackEffectsFor(core.Clip? clip) =>
      trackEffectsForClipOrIdentity(clip);

  ClipTrackEffects get selectedTrackEffects => trackEffectsFor(selectedClip);

  /// Saves [effects] on the selected clip as one undoable command
  /// (identity clears every owned property).
  void setSelectedTrackEffects(ClipTrackEffects effects) {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a video or overlay clip before applying effects.');
      notifyListeners();
      return;
    }
    updateClip(
      clip.id,
      properties: effects.toProperties(),
      commandLabel: 'Track effects',
      status: effects.isIdentity
          ? 'Mask/chroma/blend/PiP/stabilize cleared on "${clip.label}".'
          : 'Effects (${effects.describe().join(', ')}) on '
                '"${clip.label}" (applied in export; preview lists '
                'and outlines the layer).',
    );
  }

  // --- Motion tracking + layer attach (blueprint 5.5) -------------
  //
  // Classic-CV NCC template tracking (tongcut_track, no AI): sample
  // luma frames from the base clip under the selected layer, track
  // the seeded point/object, store the track on the layer clip as
  // one undoable write. Preview evaluates it at the playhead;
  // export compiles the same samples to expressions.

  bool _trackingRunning = false;
  bool get trackingRunning => _trackingRunning;

  /// Attach stored on the selected clip, null when none/unreadable.
  MotionAttach? get selectedMotionAttach =>
      motionAttachForClipOrNull(selectedClip);

  /// Runs point/object tracking for the selected layer clip
  /// (overlay/text/sticker) against the base video clip it overlaps.
  /// [seedX]/[seedY] are normalised frame coordinates at the layer
  /// start; object mode also takes the rectangle size fractions.
  /// Returns false with the reason in [status] on any refusal —
  /// nothing is stored unless a real track was measured.
  Future<bool> trackSelectedLayer({
    required MotionTrackMode mode,
    required double seedX,
    required double seedY,
    double objectWidthFraction = 0.25,
    double objectHeightFraction = 0.25,
  }) async {
    final layer = selectedClip;
    final layerTrack = layer == null ? null : trackOfClip(layer.id);
    if (layer == null ||
        layerTrack == null ||
        (layerTrack.type != core.TrackType.overlay &&
            layerTrack.type != core.TrackType.text &&
            layerTrack.type != core.TrackType.sticker)) {
      _setStatus(
        'Select an overlay, text or sticker layer to attach to a '
        'motion track.',
      );
      notifyListeners();
      return false;
    }
    if (_trackingRunning) return false;
    final source = videoTrack?.clipAt(
      layer.start > Duration.zero ? layer.start : Duration.zero,
    );
    if (source == null || source.mediaId == null) {
      _setStatus('No base video clip under "${layer.label}" to track against.');
      notifyListeners();
      return false;
    }
    if (source.freezeFrame || source.reversed) {
      _setStatus(
        'Base clip "${source.label}" is ${source.freezeFrame ? 'frozen' : 'reversed'}; '
        'tracking needs forward motion. Un-freeze/un-reverse it first.',
      );
      notifyListeners();
      return false;
    }
    final asset = _bin[source.mediaId];
    if (asset == null) {
      _setStatus('Base clip "${source.label}" media is not in the bin.');
      notifyListeners();
      return false;
    }
    final ({
      List<Duration> timelineTimes,
      List<Duration> sourceTimes,
      double samplesPerSecond,
    })
    plan;
    try {
      plan = trackingSamplePlan(
        layer: layer,
        source: source,
        projectFps: project.fps,
      );
    } on StateError catch (e) {
      _setStatus(e.message);
      notifyListeners();
      return false;
    }
    _trackingRunning = true;
    _setStatus(
      'Tracking ${mode.name} on "${source.label}" '
      '(${plan.timelineTimes.length} sampled frames at '
      '${plan.samplesPerSecond.toStringAsFixed(1)}/s)…',
    );
    notifyListeners();
    try {
      final frames = <track.GrayFrame>[];
      for (final sourceTime in plan.sourceTimes) {
        final png = await gateway.extractFrame(
          asset.uri,
          at: sourceTime,
          maxWidth: 320,
        );
        if (png == null) {
          _setStatus(
            'Could not read a frame of "${source.label}" at '
            '${sourceTime.inMilliseconds}ms; tracking stopped, '
            'nothing stored.',
          );
          return false;
        }
        final codec = await ui.instantiateImageCodec(png);
        final info = await codec.getNextFrame();
        final data = await info.image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        if (data == null) {
          _setStatus('Could not decode a sampled frame; nothing stored.');
          return false;
        }
        frames.add(
          track.GrayFrame.fromRgba(
            info.image.width,
            info.image.height,
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          ),
        );
      }
      final seed = track.Vec2(
        seedX.clamp(0.02, 0.98).toDouble(),
        seedY.clamp(0.02, 0.98).toDouble(),
      );
      final motionTrack = mode == MotionTrackMode.point
          ? track.trackPoint(
              frames: frames,
              times: plan.timelineTimes,
              seed: seed,
            )
          : track.trackObject(
              frames: frames,
              times: plan.timelineTimes,
              centre: seed,
              widthFraction: objectWidthFraction,
              heightFraction: objectHeightFraction,
            );
      final existing = motionAttachForClipOrNull(layer);
      final attach = MotionAttach(
        track: motionTrack,
        mode: mode,
        sourceClipId: source.id,
        offsetX: existing?.offsetX ?? 0,
        offsetY: existing?.offsetY ?? 0,
        followScale: existing?.followScale ?? true,
        followRotation: existing?.followRotation ?? false,
      );
      final low = motionTrack.lowConfidenceSpans();
      updateClip(
        layer.id,
        properties: {
          motionAttachProperty: attach.toJson(),
          // The track owns placement: PiP/blend would fight it in
          // export, so they clear in the same undoable write.
          pipProperty: null,
          blendProperty: null,
        },
        commandLabel: 'Motion track attach',
        status:
            '"${layer.label}" attached to ${mode.name} track on '
            '"${source.label}": ${motionTrack.samples.length} samples, '
            'mean confidence '
            '${(motionTrack.meanConfidence * 100).round()}%'
            '${low.isEmpty ? '' : ', ${low.length} low-confidence span(s) — correct at the playhead or re-seed'}'
            ' (preview follows at the playhead; export encodes the '
            'same track).',
      );
      return true;
    } on ArgumentError catch (e) {
      _setStatus('Tracking refused: ${e.message}');
      notifyListeners();
      return false;
    } on Object catch (e) {
      _setStatus('Tracking failed: $e');
      notifyListeners();
      return false;
    } finally {
      _trackingRunning = false;
      notifyListeners();
    }
  }

  /// Saves attach settings (offset / follow toggles) undoably.
  void setSelectedMotionAttach(MotionAttach? attach) {
    final layer = selectedClip;
    if (layer == null) return;
    updateClip(
      layer.id,
      properties: {motionAttachProperty: attach?.toJson()},
      commandLabel: 'Motion track attach',
      status: attach == null
          ? 'Motion track detached from "${layer.label}".'
          : 'Attach settings updated on "${layer.label}" '
                '(preview and export share the track).',
    );
  }

  /// Manual correction at the playhead: nudges the attached layer
  /// centre to ([centreX], [centreY]) normalised, stored as a
  /// correction keyframe that survives re-tracking.
  void correctSelectedMotionAttach(double centreX, double centreY) {
    final layer = selectedClip;
    final attach = motionAttachForClipOrNull(layer);
    if (layer == null || attach == null) return;
    // Desired tracked-point position = desired centre minus offset.
    final corrected = attach.track.withManualPosition(
      _playhead,
      track.Vec2(centreX - attach.offsetX, centreY - attach.offsetY),
    );
    setSelectedMotionAttach(attach.copyWith(track: corrected));
  }

  /// PiP height as a canvas-height fraction for [widthFraction]
  /// of canvas width, preserving the asset aspect.
  double _pipHeightFraction(
    media.ProbedMediaAsset asset,
    double widthFraction,
  ) {
    final sourceW = asset.probe.displayWidth ?? project.canvas.width;
    final sourceH = asset.probe.displayHeight ?? project.canvas.height;
    if (sourceW <= 0 || project.canvas.height <= 0) {
      return widthFraction * 9 / 16;
    }
    return widthFraction *
        project.canvas.width *
        sourceH /
        sourceW /
        project.canvas.height;
  }

  /// Adds an already-imported bin asset as an overlay (PiP) clip
  /// at the playhead, creating the overlay track on first use.
  /// One undoable command; selects the new clip so the Effects
  /// sheet can immediately mask/key/blend/place it. Audio assets
  /// are refused honestly (overlay is a video layer).
  core.Clip? addOverlayClipFromBin(String mediaId) {
    final asset = _bin[mediaId];
    if (asset == null) return null;
    if (asset.kind == media.MediaKind.audio) {
      _setStatus(
        '"${asset.displayName}" is audio; PiP overlays need a '
        'video or image clip.',
      );
      notifyListeners();
      return null;
    }
    final duration = asset.duration ?? const Duration(seconds: 3);
    final clipId = _toolClipId('overlay');
    late core.Clip created;
    _session.execute(
      core.TransformProjectCommand('Add PiP overlay', (p) {
        var tl = p.timeline;
        var track = tl.tracks
            .where((t) => t.type == core.TrackType.overlay)
            .firstOrNull;
        if (track == null) {
          var trackId = 'track-overlay';
          var suffix = 2;
          while (tl.tracks.any((t) => t.id == trackId)) {
            trackId = 'track-overlay-${suffix++}';
          }
          track = core.Track(
            id: trackId,
            type: core.TrackType.overlay,
            name: 'Overlay',
          );
          tl = tl.addTrack(track);
        }
        created = core.Clip(
          id: clipId,
          start: _placementStart(track, _playhead, duration),
          duration: duration,
          mediaId: asset.id,
          label: asset.displayName,
          properties: ClipTrackEffects(
            pip: colour.PipTransform.inCorner(
              colour.PipCorner.bottomRight,
              widthFraction: 0.35,
              // Exact height from source aspect so the corner
              // placement lands inside the canvas (inCorner's
              // default assumes 16:9).
              heightFraction: _pipHeightFraction(asset, 0.35),
              cornerRadiusFraction: 0.06,
            ),
          ).toProperties(),
        );
        tl = tl.addClip(track.id, created);
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _selectedClipId = clipId;
    _setStatus(
      'PiP overlay "${asset.displayName}" added at the playhead '
      '(bottom-right; mask/chroma/blend/place it in Effects).',
    );
    notifyListeners();
    _refreshPreview();
    return created;
  }

  // --- N4b motion: keyframes / speed curves / transitions ----------

  core.Project _withClip(
    core.Project p,
    String clipId,
    core.Clip Function(core.Clip) edit,
  ) {
    final located = p.timeline.locateClip(clipId);
    if (located == null) return p;
    final (track, current) = located;
    final updated = edit(current);
    final tl = core.Timeline(
      tracks: [
        for (final t in p.timeline.tracks)
          if (t.id == track.id)
            t.copyWith(
              clips: [for (final c in t.clips) c.id == clipId ? updated : c],
            )
          else
            t,
      ],
      transitions: p.timeline.transitions,
      markers: p.timeline.markers,
    );
    return p.copyWith(timeline: tl).touched(_clock());
  }

  /// Playhead position inside the selected clip, clamped to it.
  Duration get selectedLocalPlayhead {
    final clip = selectedClip;
    if (clip == null) return Duration.zero;
    final local = _playhead - clip.start;
    if (local.isNegative) return Duration.zero;
    return local > clip.duration ? clip.duration : local;
  }

  /// Adds/replaces a keyframe on the selected clip at the playhead
  /// (one undoable command). Preview and export compile the same
  /// tongcut_motion track from the render graph.
  void upsertSelectedKeyframe(
    core.KeyframeProperty property,
    double value, {
    core.Easing easing = core.Easing.easeInOut,
  }) {
    final clip = selectedClip;
    if (clip == null) return;
    final at = selectedLocalPlayhead;
    _session.execute(
      core.TransformProjectCommand(
        'Add keyframe',
        (p) => _withClip(
          p,
          clip.id,
          (c) => c.upsertKeyframe(
            property,
            core.Keyframe(time: at, value: value, easingToNext: easing),
          ),
        ),
      ),
    );
    _setStatus(
      'Keyframe ${property.name}=$value at '
      '${(at.inMicroseconds / 1e6).toStringAsFixed(2)}s on '
      '"${clip.label}" (preview and export share the motion graph).',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Removes the keyframe at [time] on [property] (undoable).
  void removeSelectedKeyframe(core.KeyframeProperty property, Duration time) {
    final clip = selectedClip;
    if (clip == null) return;
    _session.execute(
      core.TransformProjectCommand(
        'Remove keyframe',
        (p) => _withClip(p, clip.id, (c) => c.removeKeyframe(property, time)),
      ),
    );
    _setStatus('Keyframe removed on "${clip.label}".');
    notifyListeners();
    _refreshPreview();
  }

  /// Clears every keyframe track on the selected clip (undoable).
  void clearSelectedKeyframes() {
    final clip = selectedClip;
    if (clip == null) return;
    _session.execute(
      core.TransformProjectCommand(
        'Clear keyframes',
        (p) =>
            _withClip(p, clip.id, (c) => c.copyWith(keyframeTracks: const [])),
      ),
    );
    _setStatus('Keyframes cleared on "${clip.label}".');
    notifyListeners();
    _refreshPreview();
  }

  /// Static base value on the selected clip; keyframe tracks
  /// override it where present. Effect parameters write through
  /// to their static homes (blurSigma/denoise properties, grade
  /// adjustment sliders, effectOpacity base value) so the
  /// Filters/Effects panels and the keyframe sheet never hold
  /// two different static values.
  void setSelectedBaseValue(core.KeyframeProperty property, double value) {
    final clip = selectedClip;
    if (clip == null) return;
    switch (property) {
      case core.KeyframeProperty.blur:
        setSelectedEffectParams(blurSigma: value);
      case core.KeyframeProperty.denoise:
        setSelectedEffectParams(denoise: value);
      case core.KeyframeProperty.brightness:
      case core.KeyframeProperty.contrast:
      case core.KeyframeProperty.saturation:
        final grade = selectedColourGrade;
        setSelectedColourGrade(
          ColourGradeNode(
            adjustment: grade.adjustment.copyWith(
              brightness: property == core.KeyframeProperty.brightness
                  ? value
                  : null,
              contrast: property == core.KeyframeProperty.contrast
                  ? value
                  : null,
              saturation: property == core.KeyframeProperty.saturation
                  ? value
                  : null,
            ),
            hsl: grade.hsl,
            curves: grade.curves,
            wheels: grade.wheels,
            lutPath: grade.lutPath,
            lutName: grade.lutName,
            lutIntensity: grade.lutIntensity,
          ),
        );
      case core.KeyframeProperty.positionX:
      case core.KeyframeProperty.positionY:
      case core.KeyframeProperty.scale:
      case core.KeyframeProperty.rotation:
      case core.KeyframeProperty.opacity:
      case core.KeyframeProperty.volume:
      case core.KeyframeProperty.effectOpacity:
        updateClip(
          clip.id,
          baseValues: {property: value},
          commandLabel: 'Set ${property.name}',
          status:
              '${property.name} set on "${clip.label}" '
              '(preview and export share the motion graph).',
        );
    }
  }

  /// Static (un-keyframed) effect-parameter value on [clip]:
  /// blurSigma/denoise properties, grade adjustment sliders,
  /// effectOpacity base value. The keyframe sheet shows the
  /// track value at the playhead when a track exists, else this.
  double staticEffectValue(core.Clip clip, core.KeyframeProperty property) {
    double prop(String key) {
      final v = clip.properties[key];
      return v is num ? v.toDouble() : 0;
    }

    return switch (property) {
      core.KeyframeProperty.blur => prop('blurSigma'),
      core.KeyframeProperty.denoise => prop('denoise'),
      core.KeyframeProperty.brightness => colourGradeFor(
        clip,
      ).adjustment.brightness,
      core.KeyframeProperty.contrast => colourGradeFor(
        clip,
      ).adjustment.contrast,
      core.KeyframeProperty.saturation => colourGradeFor(
        clip,
      ).adjustment.saturation,
      core.KeyframeProperty.effectOpacity =>
        clip.baseValues[core.KeyframeProperty.effectOpacity] ?? 1,
      _ =>
        clip.baseValues[property] ?? core.keyframePropertyDefaults[property]!,
    };
  }

  /// Stored speed curve on the selected clip, null when none or
  /// unreadable (export refuses unreadable curves honestly).
  StoredSpeedCurve? get selectedSpeedCurve {
    final clip = selectedClip;
    if (clip == null) return null;
    try {
      return speedCurveForClip(clip);
    } on Object {
      return null;
    }
  }

  /// Applies a speed curve (or constant speed) to the selected
  /// clip as one undoable command: timeline duration follows the
  /// curve integral and following clips on the track ripple by the
  /// same delta so adjacency (and transitions) survive. A
  /// transition that no longer fits the shorter clip is removed
  /// and named in the status, never silently kept invalid.
  void setSelectedSpeedCurve(motion.SpeedCurve curve, {String? presetId}) {
    final clip = selectedClip;
    if (clip == null) return;
    if (clip.freezeFrame) {
      _setStatus('Speed curves do not apply to a freeze frame.');
      notifyListeners();
      return;
    }
    final span = sourceSpanForClip(clip);
    final updated = applySpeedCurveToClip(
      clip,
      curve,
      span,
      presetId: presetId,
    );
    final delta = updated.duration - clip.duration;
    var removedTransition = false;
    _session.execute(
      core.TransformProjectCommand('Set speed', (p) {
        final located = p.timeline.locateClip(clip.id);
        if (located == null) return p;
        final (track, _) = located;
        final clips = [
          for (final c in track.clips)
            if (c.id == clip.id)
              updated
            else if (c.start >= clip.end)
              c.copyWith(start: c.start + delta)
            else
              c,
        ];
        final byId = {for (final c in clips) c.id: c};
        final transitions = <core.Transition>[];
        for (final t in p.timeline.transitions) {
          final from = byId[t.fromClipId];
          final to = byId[t.toClipId];
          if (from != null && to != null) {
            final shorter = from.duration < to.duration
                ? from.duration
                : to.duration;
            if (from.end != to.start || t.duration > shorter) {
              removedTransition = true;
              continue;
            }
          }
          transitions.add(t);
        }
        // Markers follow the ripple: markers inside the retimed
        // clip scale with its duration (same content point),
        // markers at/after its old end shift by the delta.
        final ratio = clip.duration.inMicroseconds == 0
            ? 1.0
            : updated.duration.inMicroseconds / clip.duration.inMicroseconds;
        final markers = [
          for (final m in p.timeline.markers)
            if (m.time >= clip.start && m.time < clip.end)
              m.copyWith(
                time:
                    clip.start +
                    Duration(
                      microseconds:
                          ((m.time - clip.start).inMicroseconds * ratio)
                              .round(),
                    ),
              )
            else if (m.time >= clip.end)
              m.copyWith(time: m.time + delta)
            else
              m,
        ];
        final tl = core.Timeline(
          tracks: [
            for (final t in p.timeline.tracks)
              if (t.id == track.id) t.copyWith(clips: clips) else t,
          ],
          transitions: transitions,
          markers: markers,
        );
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _setStatus(
      'Speed ${curve.isConstant ? '${curve.points.first.speed}x' : 'curve (avg ${updated.speed.toStringAsFixed(2)}x)'} '
      'on "${clip.label}": ${(updated.duration.inMicroseconds / 1e6).toStringAsFixed(2)}s '
      'on the timeline${removedTransition ? '; a transition that no longer fit was removed' : ''}. '
      'Video and audio retime through the curve (audio in '
      'pitch-preserved segments, sync exact at slice boundaries).',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Next clip after the selected one on its track, if adjacent.
  core.Clip? get nextClipAfterSelected {
    final clip = selectedClip;
    if (clip == null) return null;
    final located = timeline.locateClip(clip.id);
    if (located == null) return null;
    final clips = located.$1.clips;
    final index = clips.indexWhere((c) => c.id == clip.id);
    if (index < 0 || index + 1 >= clips.length) return null;
    final next = clips[index + 1];
    return next.start == clip.end ? next : null;
  }

  /// Motion transition after the selected clip, if any.
  motion.TransitionInstance? get selectedTransition {
    final clip = selectedClip;
    if (clip == null) return null;
    final transition = timeline.transitionAfter(clip.id);
    if (transition == null) return null;
    try {
      return transitionInstanceFor(transition);
    } on Object {
      return null;
    }
  }

  /// Sets (or clears, with null) the transition between the
  /// selected clip and the next adjacent clip, one undoable
  /// command. Export joins them with xfade/acrossfade; total
  /// duration shrinks by the transition length, as in the preview
  /// window (last part of the outgoing clip).
  void setSelectedTransition(motion.TransitionInstance? instance) {
    final clip = selectedClip;
    final next = nextClipAfterSelected;
    if (clip == null) return;
    if (next == null) {
      _setStatus(
        'Transitions need a next clip directly after "${clip.label}".',
      );
      notifyListeners();
      return;
    }
    if (instance != null) {
      final shorter = clip.duration < next.duration
          ? clip.duration
          : next.duration;
      if (instance.durationSeconds > shorter.inMicroseconds / 1e6 + 1e-9) {
        _setStatus(
          'Transition ${instance.durationSeconds}s is longer than the '
          'shorter clip (${(shorter.inMicroseconds / 1e6).toStringAsFixed(2)}s).',
        );
        notifyListeners();
        return;
      }
    }
    _session.execute(
      core.TransformProjectCommand(
        instance == null ? 'Remove transition' : 'Set transition',
        (p) {
          var tl = p.timeline;
          final existing = tl.transitionAfter(clip.id);
          if (existing != null) tl = tl.removeTransition(existing.id);
          if (instance != null) {
            tl = tl.addTransition(
              core.Transition(
                id: 'transition-${clip.id}-${next.id}',
                fromClipId: clip.id,
                toClipId: next.id,
                kind: coreKindForMotion(instance),
                duration: Duration(
                  microseconds: (instance.durationSeconds * 1e6).round(),
                ),
                params: {transitionParam: instance.toJson()},
              ),
            );
          }
          return p.copyWith(timeline: tl).touched(_clock());
        },
      ),
    );
    _setStatus(
      instance == null
          ? 'Transition removed after "${clip.label}".'
          : 'Transition ${instance.presetId ?? instance.kind.name} '
                '${instance.durationSeconds}s after "${clip.label}" '
                '(xfade in export; preview blends the same window).',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Deletes one clip (undoable). With [ripple] later clips on
  /// the same track shift left to close the gap.
  void deleteClip(String clipId, {bool ripple = false}) {
    final clip = timeline.clipById(clipId);
    if (clip == null) return;
    try {
      _session.execute(
        core.TransformProjectCommand(
          ripple ? 'Ripple delete ${clip.label}' : 'Delete ${clip.label}',
          (p) => p
              .copyWith(timeline: p.timeline.removeClip(clipId, ripple: ripple))
              .touched(_clock()),
        ),
      );
    } on Object catch (e) {
      _setStatus('Delete rejected: $e');
      notifyListeners();
      return;
    }
    _pruneSelection();
    _setStatus(
      ripple
          ? 'Ripple-deleted "${clip.label}"; following clips '
                'shifted left (undoable).'
          : 'Deleted "${clip.label}" (undoable).',
    );
    notifyListeners();
    _refreshPreview();
  }

  String _freshClipId(String base) {
    var n = 1;
    while (timeline.clipById('$base-$n') != null) {
      n++;
    }
    return '$base-$n';
  }

  /// Duplicates the selected clip immediately after itself,
  /// rippling following clips right (undoable). The copy keeps
  /// source window, speed, keyframes and effects.
  void duplicateSelectedClip() {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip to duplicate.');
      notifyListeners();
      return;
    }
    final newId = _freshClipId('${clip.id}-copy');
    try {
      _session.execute(
        core.TransformProjectCommand(
          'Duplicate ${clip.label}',
          (p) => p
              .copyWith(
                timeline: p.timeline.duplicateClip(
                  clip.id,
                  newId,
                  ripple: true,
                ),
              )
              .touched(_clock()),
        ),
      );
    } on Object catch (e) {
      _setStatus('Duplicate rejected: $e');
      notifyListeners();
      return;
    }
    _selectedClipId = newId;
    _setStatus(
      'Duplicated "${clip.label}"; following clips shifted '
      'right (undoable).',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Replaces the selected clip's media with bin asset [mediaId],
  /// keeping timing, speed, keyframes and effects (undoable).
  /// Refuses honestly when the asset is missing, the wrong kind
  /// for the track, or too short for the clip's source window —
  /// never a silent clamp or a broken link.
  void replaceSelectedClipMedia(String mediaId) {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip, then replace its media.');
      notifyListeners();
      return;
    }
    final asset = _bin[mediaId];
    if (asset == null) {
      _setStatus(
        'Replace rejected: that media is not in the bin '
        '(broken link). Import it first.',
      );
      notifyListeners();
      return;
    }
    final located = timeline.locateClip(clip.id);
    final trackType = located?.$1.type;
    final needsVideo =
        trackType == core.TrackType.video ||
        trackType == core.TrackType.overlay;
    final needsAudio = trackType == core.TrackType.audio;
    if (needsVideo && asset.kind == media.MediaKind.audio) {
      _setStatus(
        'Replace rejected: "${asset.displayName}" is audio-only; '
        'this clip needs video or an image.',
      );
      notifyListeners();
      return;
    }
    if (needsAudio && !asset.probe.hasAudio) {
      _setStatus(
        'Replace rejected: "${asset.displayName}" has no audio '
        'stream for this audio clip.',
      );
      notifyListeners();
      return;
    }
    if (clip.mediaId == null) {
      _setStatus(
        'Replace rejected: "${clip.label}" is a generated clip '
        'with no media to replace.',
      );
      notifyListeners();
      return;
    }
    final assetDuration = asset.duration;
    final neededEnd = clip.freezeFrame
        ? clip.sourceIn + const Duration(milliseconds: 1)
        : clip.sourceIn + clip.sourceDuration;
    if (assetDuration != null && assetDuration < neededEnd) {
      _setStatus(
        'Replace rejected: "${asset.displayName}" is '
        '${(assetDuration.inMicroseconds / 1e6).toStringAsFixed(1)}s '
        'but the clip reads source up to '
        '${(neededEnd.inMicroseconds / 1e6).toStringAsFixed(1)}s. '
        'Trim the clip first or pick longer media.',
      );
      notifyListeners();
      return;
    }
    try {
      _session.execute(
        core.TransformProjectCommand(
          'Replace media of ${clip.label}',
          (p) => p
              .copyWith(
                timeline: p.timeline.replaceClipMedia(
                  clip.id,
                  mediaId,
                  label: asset.displayName,
                ),
              )
              .touched(_clock()),
        ),
      );
    } on Object catch (e) {
      _setStatus('Replace rejected: $e');
      notifyListeners();
      return;
    }
    _setStatus(
      'Replaced "${clip.label}" media with '
      '"${asset.displayName}"; timing and effects kept (undoable).',
    );
    notifyListeners();
    _refreshPreview();
  }

  // --- template media slots (slice 7) --------------------------------

  /// Template media-slot clips in timeline order (empty or filled).
  List<core.Clip> get templateSlots => templateSlotClips(timeline);

  /// How many template slots already carry the user's media.
  int get filledTemplateSlotCount =>
      templateSlots.where((c) => c.mediaId != null).length;

  motion.TransitionInstance _clampedTransition(
    motion.TransitionInstance instance,
    Duration shorter,
  ) {
    final maxSeconds = shorter.inMicroseconds / 1e6;
    if (instance.durationSeconds <= maxSeconds) return instance;
    return motion.TransitionInstance(
      kind: instance.kind,
      durationSeconds: maxSeconds,
      direction: instance.direction,
      fadeThrough: instance.fadeThrough,
      softness: instance.softness,
      intensity: instance.intensity,
      easing: instance.easing,
      audioCrossfade: instance.audioCrossfade,
      audioCurve: instance.audioCurve,
      presetId: instance.presetId,
      xfadeOverride: instance.xfadeOverride,
    );
  }

  /// Fills (or replaces) template slot [clipId] with bin asset
  /// [mediaId] as one undoable command. Slot timing, speed,
  /// keyframes and effects are kept; the slot stays addressable
  /// (`templateSlot` kept, `templatePlaceholder` cleared). On first
  /// fill the template's own pack grade ([templateGrade] /
  /// [packFilterId]) and slot transitions apply for real through
  /// the same render graph / xfade export compiles — a grade the
  /// user already set is never overwritten, and an existing
  /// transition is never replaced. Refuses honestly (status set,
  /// project untouched) for a non-slot clip, missing bin media,
  /// wrong media kind for the track, or media too short for the
  /// slot. Returns true on success.
  bool fillTemplateSlot(
    String clipId,
    String mediaId, {
    ColourGradeNode? templateGrade,
    String? packFilterId,
    motion.TransitionInstance? transitionIn,
    motion.TransitionInstance? transitionOut,
  }) {
    final located = timeline.locateClip(clipId);
    if (located == null || !isTemplateSlotClip(located.$2)) {
      _setStatus('That clip is not a template media slot.');
      notifyListeners();
      return false;
    }
    final (track, clip) = located;
    final asset = _bin[mediaId];
    if (asset == null) {
      _setStatus(
        'Slot fill rejected: that media is not in the bin '
        '(broken link). Import it first.',
      );
      notifyListeners();
      return false;
    }
    final needsVisual =
        track.type == core.TrackType.video ||
        track.type == core.TrackType.overlay;
    final needsAudio = track.type == core.TrackType.audio;
    if (!needsVisual && !needsAudio) {
      _setStatus(
        'Slot fill rejected: ${templateSlotName(clip)} is on a '
        '${track.type.name} track, which takes no media.',
      );
      notifyListeners();
      return false;
    }
    if (needsVisual && asset.kind == media.MediaKind.audio) {
      _setStatus(
        'Slot fill rejected: "${asset.displayName}" is audio-only; '
        '${templateSlotName(clip)} needs video or an image.',
      );
      notifyListeners();
      return false;
    }
    if (needsAudio && !asset.probe.hasAudio) {
      _setStatus(
        'Slot fill rejected: "${asset.displayName}" has no audio '
        'stream for ${templateSlotName(clip)}.',
      );
      notifyListeners();
      return false;
    }
    // Keep the trimmed source window when the new media covers it;
    // otherwise restart at the source head rather than reading past
    // the end. Still too short for the slot: refuse, never clamp.
    var sourceIn = clip.sourceIn;
    final assetDuration = asset.duration;
    if (assetDuration != null && asset.kind != media.MediaKind.image) {
      if (sourceIn + clip.sourceDuration > assetDuration) {
        sourceIn = Duration.zero;
      }
      if (clip.sourceDuration > assetDuration) {
        _setStatus(
          'Slot fill rejected: "${asset.displayName}" is '
          '${(assetDuration.inMicroseconds / 1e6).toStringAsFixed(1)}s '
          'but ${templateSlotName(clip)} runs '
          '${(clip.duration.inMicroseconds / 1e6).toStringAsFixed(1)}s. '
          'Shorten the slot or pick longer media.',
        );
        notifyListeners();
        return false;
      }
    }
    final slots = templateSlots;
    final index = slots.indexWhere((c) => c.id == clipId);
    final prev = index > 0 ? slots[index - 1] : null;
    final next = index >= 0 && index + 1 < slots.length
        ? slots[index + 1]
        : null;
    try {
      _session.execute(
        core.TransformProjectCommand(
          'Fill ${templateSlotName(clip)} with ${asset.displayName}',
          (p) {
            final loc = p.timeline.locateClip(clipId);
            if (loc == null) return p;
            final (t, current) = loc;
            final properties = {...current.properties};
            properties['templatePlaceholder'] = false;
            if (templateGrade != null &&
                !templateGrade.isIdentity &&
                properties[colourGradeProperty] == null) {
              properties[colourGradeProperty] = templateGrade.toJson();
              if (packFilterId != null) {
                properties['packFilterId'] = packFilterId;
              }
            }
            final updated = current.copyWith(
              mediaId: mediaId,
              label: asset.displayName,
              sourceIn: sourceIn,
              properties: properties,
            );
            var tl = core.Timeline(
              tracks: [
                for (final tr in p.timeline.tracks)
                  if (tr.id == t.id)
                    tr.copyWith(
                      clips: [
                        for (final c in tr.clips) c.id == clipId ? updated : c,
                      ],
                    )
                  else
                    tr,
              ],
              transitions: p.timeline.transitions,
              markers: p.timeline.markers,
            );
            final coreAsset = core.MediaAsset.fromJson(asset.toCoreMediaJson());
            var project = p.mediaById(mediaId) == null
                ? p.addMedia(coreAsset)
                : p;
            void addSlotTransition(
              core.Clip? from,
              core.Clip? to,
              motion.TransitionInstance? instance,
            ) {
              if (from == null || to == null || instance == null) return;
              if (from.end != to.start) return;
              if (tl.transitionAfter(from.id) != null) return;
              final shorter = from.duration < to.duration
                  ? from.duration
                  : to.duration;
              final clamped = _clampedTransition(instance, shorter);
              tl = tl.addTransition(
                core.Transition(
                  id: 'transition-${from.id}-${to.id}',
                  fromClipId: from.id,
                  toClipId: to.id,
                  kind: coreKindForMotion(clamped),
                  duration: Duration(
                    microseconds: (clamped.durationSeconds * 1e6).round(),
                  ),
                  params: {transitionParam: clamped.toJson()},
                ),
              );
            }

            addSlotTransition(prev, updated, transitionIn);
            addSlotTransition(updated, next, transitionOut);
            project = project.copyWith(timeline: tl);
            return project.touched(_clock());
          },
        ),
      );
    } on Object catch (e) {
      _setStatus('Slot fill rejected: $e');
      notifyListeners();
      return false;
    }
    _selectedClipId = clipId;
    _setStatus(
      '${templateSlotName(clip)} filled with '
      '"${asset.displayName}" '
      '($filledTemplateSlotCount of ${templateSlots.length} slots '
      'filled; undoable).',
    );
    notifyListeners();
    _refreshPreview();
    return true;
  }

  /// Clears template slot [clipId] back to an empty placeholder
  /// (undoable). Slot timing/grade/transitions stay; export
  /// refuses by name while any slot is empty.
  bool clearTemplateSlot(String clipId) {
    final clip = timeline.clipById(clipId);
    if (clip == null || !isTemplateSlotClip(clip)) {
      _setStatus('That clip is not a template media slot.');
      notifyListeners();
      return false;
    }
    if (clip.mediaId == null) {
      _setStatus('${templateSlotName(clip)} is already empty.');
      notifyListeners();
      return false;
    }
    _session.execute(
      core.TransformProjectCommand('Clear ${templateSlotName(clip)}', (p) {
        final loc = p.timeline.locateClip(clipId);
        if (loc == null) return p;
        final (t, current) = loc;
        final updated = current.copyWith(
          mediaId: null,
          label: '${templateSlotName(current)} — add media',
          sourceIn: Duration.zero,
          properties: {...current.properties, 'templatePlaceholder': true},
        );
        final tl = core.Timeline(
          tracks: [
            for (final tr in p.timeline.tracks)
              if (tr.id == t.id)
                tr.copyWith(
                  clips: [
                    for (final c in tr.clips) c.id == clipId ? updated : c,
                  ],
                )
              else
                tr,
          ],
          transitions: p.timeline.transitions,
          markers: p.timeline.markers,
        );
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _setStatus(
      '${templateSlotName(clip)} cleared back to a placeholder '
      '(undoable). Export refuses while a slot is empty.',
    );
    notifyListeners();
    _refreshPreview();
    return true;
  }

  /// Trims template slot [clipId]: [sourceIn] chooses which part
  /// of the source fills the slot; [duration] changes how long the
  /// slot runs and ripples every later clip (all tracks, so
  /// template text/audio stay in sync) by the same delta. One
  /// undoable command; refusals leave the project untouched.
  bool trimTemplateSlot(
    String clipId, {
    Duration? sourceIn,
    Duration? duration,
  }) {
    final clip = timeline.clipById(clipId);
    if (clip == null || !isTemplateSlotClip(clip)) {
      _setStatus('That clip is not a template media slot.');
      notifyListeners();
      return false;
    }
    final newDuration = duration ?? clip.duration;
    final newSourceIn = sourceIn ?? clip.sourceIn;
    if (newDuration < const Duration(milliseconds: 200) ||
        newDuration > const Duration(seconds: 60)) {
      _setStatus('Slot length must be 0.2s to 60s.');
      notifyListeners();
      return false;
    }
    if (newSourceIn.isNegative) {
      _setStatus('Slot source start must not be negative.');
      notifyListeners();
      return false;
    }
    final asset = clip.mediaId == null ? null : _bin[clip.mediaId];
    if (asset?.duration != null && asset!.kind != media.MediaKind.image) {
      final sourceSpan = clip.freezeFrame
          ? const Duration(milliseconds: 1)
          : Duration(
              microseconds: (newDuration.inMicroseconds * clip.speed).round(),
            );
      if (newSourceIn + sourceSpan > asset.duration!) {
        _setStatus(
          'Slot trim rejected: source window '
          '${(newSourceIn.inMicroseconds / 1e6).toStringAsFixed(1)}s–'
          '${((newSourceIn + sourceSpan).inMicroseconds / 1e6).toStringAsFixed(1)}s '
          'runs past "${asset.displayName}" '
          '(${(asset.duration!.inMicroseconds / 1e6).toStringAsFixed(1)}s).',
        );
        notifyListeners();
        return false;
      }
    }
    final delta = newDuration - clip.duration;
    final oldEnd = clip.end;
    try {
      _session.execute(
        core.TransformProjectCommand('Trim ${templateSlotName(clip)}', (p) {
          final tracks = <core.Track>[];
          for (final tr in p.timeline.tracks) {
            tracks.add(
              tr.copyWith(
                clips: [
                  for (final c in tr.clips)
                    if (c.id == clipId)
                      c.copyWith(
                        duration: newDuration,
                        sourceIn: newSourceIn,
                        keyframeTracks: [
                          for (final kt in c.keyframeTracks.values)
                            if (kt.isNotEmpty)
                              kt.window(Duration.zero, newDuration),
                        ],
                      )
                    else if (delta != Duration.zero && c.start >= oldEnd)
                      c.copyWith(start: c.start + delta)
                    else
                      c,
                ],
              ),
            );
          }
          // A slot transition longer than the shortened slot would
          // refuse export; clamp it to the new shorter side.
          final byId = {
            for (final tr in tracks)
              for (final c in tr.clips) c.id: c,
          };
          final transitions = <core.Transition>[];
          for (final tr in p.timeline.transitions) {
            final from = byId[tr.fromClipId];
            final to = byId[tr.toClipId];
            if (from == null || to == null) {
              transitions.add(tr);
              continue;
            }
            final shorter = from.duration < to.duration
                ? from.duration
                : to.duration;
            if (tr.duration > shorter && tr.kind != core.TransitionKind.cut) {
              transitions.add(
                core.Transition(
                  id: tr.id,
                  fromClipId: tr.fromClipId,
                  toClipId: tr.toClipId,
                  kind: tr.kind,
                  duration: shorter,
                  params: tr.params,
                ),
              );
            } else {
              transitions.add(tr);
            }
          }
          final tl = core.Timeline(
            tracks: tracks,
            transitions: transitions,
            markers: p.timeline.markers,
          );
          return p.copyWith(timeline: tl).touched(_clock());
        }),
      );
    } on Object catch (e) {
      _setStatus('Slot trim rejected: $e');
      notifyListeners();
      return false;
    }
    _setStatus(
      '${templateSlotName(clip)} trimmed to '
      '${(newDuration.inMicroseconds / 1e6).toStringAsFixed(1)}s '
      'from source '
      '${(newSourceIn.inMicroseconds / 1e6).toStringAsFixed(1)}s'
      '${delta == Duration.zero ? '' : '; later clips rippled'} '
      '(undoable).',
    );
    notifyListeners();
    _refreshPreview();
    return true;
  }

  /// Probes/validates the file at [path] (same gateway path as
  /// [importFile]) and fills template slot [clipId] with it,
  /// without appending a timeline clip. Returns true on success.
  Future<bool> importIntoTemplateSlot(
    String clipId,
    String path, {
    ColourGradeNode? templateGrade,
    String? packFilterId,
    motion.TransitionInstance? transitionIn,
    motion.TransitionInstance? transitionOut,
  }) async {
    final trimmed = path.trim();
    if (trimmed.isEmpty) {
      _setStatus('Enter a media file path for the slot.');
      notifyListeners();
      return false;
    }
    _busy = true;
    notifyListeners();
    try {
      final json = await gateway.probeJson(trimmed);
      var id = 'media-${++_mediaCounter}';
      while (_bin.containsKey(id) || project.mediaById(id) != null) {
        id = 'media-${++_mediaCounter}';
      }
      final asset = media.FfprobeParser.parseAsset(
        json,
        id: id,
        uri: trimmed,
        importedAt: _clock().toUtc(),
      );
      final validation = media.ImportValidator.validate(
        trimmed,
        probe: asset.probe,
      );
      if (!validation.isAccepted) {
        _setStatus(
          'Import rejected: '
          '${validation.issues.where((i) => i.isError).map((i) => i.message).join(' ')}',
        );
        return false;
      }
      _bin[id] = asset;
      _maybeGenerateProxy(asset);
      _ensureWaveform(asset);
      _warnings = [
        for (final issue in validation.issues)
          if (!issue.isError) issue.message,
      ];
      return fillTemplateSlot(
        clipId,
        id,
        templateGrade: templateGrade,
        packFilterId: packFilterId,
        transitionIn: transitionIn,
        transitionOut: transitionOut,
      );
    } on media.ProbeException catch (e) {
      _setStatus('Import failed: ${e.message}');
      return false;
    } on MediaGatewayException catch (e) {
      _setStatus('Import failed: ${e.message}');
      return false;
    } finally {
      _busy = false;
      notifyListeners();
      _refreshPreview();
    }
  }

  /// Fills template slot [clipId] from the system picker (first
  /// pick only — one slot, one file). Desktop without a picker
  /// bridge refuses honestly; use the file-path fill there.
  Future<bool> importIntoTemplateSlotFromPicker(
    String clipId, {
    required bool gallery,
    ColourGradeNode? templateGrade,
    String? packFilterId,
    motion.TransitionInstance? transitionIn,
    motion.TransitionInstance? transitionOut,
  }) async {
    final bridge = nativeBridge;
    if (bridge == null) {
      _setStatus(
        'The system picker is not available on this platform; '
        'fill the slot from a file path instead.',
      );
      notifyListeners();
      return false;
    }
    final List<String> paths;
    try {
      paths = await bridge.pickMedia(gallery: gallery);
    } on Exception catch (e) {
      _setStatus('Import failed: $e');
      notifyListeners();
      return false;
    }
    if (paths.isEmpty) {
      _setStatus('Slot fill cancelled.');
      notifyListeners();
      return false;
    }
    return importIntoTemplateSlot(
      clipId,
      paths.first,
      templateGrade: templateGrade,
      packFilterId: packFilterId,
      transitionIn: transitionIn,
      transitionOut: transitionOut,
    );
  }

  /// Toggles reverse playback on the selected clip (undoable).
  /// Export/preview-audio chunk-reverse the trimmed window
  /// (bounded memory) and retime in playback order, so variable
  /// speed curves combine with reverse; preview picture is the
  /// labelled still path mapped to the exact reversed source
  /// instant.
  void toggleSelectedReverse() {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip to reverse.');
      notifyListeners();
      return;
    }
    final asset = clip.mediaId == null ? null : _bin[clip.mediaId];
    if (clip.mediaId != null && asset == null) {
      _setStatus(
        'Reverse rejected: media for "${clip.label}" is not in '
        'the bin (broken link). Re-import it first.',
      );
      notifyListeners();
      return;
    }
    if (asset != null && asset.kind == media.MediaKind.image) {
      _setStatus(
        'Reverse rejected: "${clip.label}" is a still image; '
        'there is no motion to reverse.',
      );
      notifyListeners();
      return;
    }
    try {
      // Variable curves combine with reverse (chunked reverse,
      // then the curve in playback order); only unreadable
      // curve data refuses.
      speedCurveForClip(clip);
    } on Object {
      _setStatus(
        'Reverse rejected: speed curve on "${clip.label}" is '
        'unreadable; reset it in Edit > Speed.',
      );
      notifyListeners();
      return;
    }
    try {
      _session.execute(
        core.TransformProjectCommand(
          clip.reversed ? 'Un-reverse ${clip.label}' : 'Reverse ${clip.label}',
          (p) => p
              .copyWith(
                timeline: p.timeline.setClipReversed(clip.id, !clip.reversed),
              )
              .touched(_clock()),
        ),
      );
    } on Object catch (e) {
      _setStatus('Reverse rejected: $e');
      notifyListeners();
      return;
    }
    _setStatus(
      clip.reversed
          ? '"${clip.label}" plays forwards again (undoable).'
          : '"${clip.label}" reversed (undoable). Export reverses '
                'in bounded chunks; preview shows the exact '
                'reversed frame as a labelled still.',
    );
    notifyListeners();
    _refreshPreview();
  }

  /// Source instant shown at clip-local [local] (freeze/reverse/
  /// speed aware) — the one mapping preview and freeze share.
  Duration sourceInstantAt(core.Clip clip, Duration local) {
    if (clip.freezeFrame) return clip.sourceIn;
    final clamped = local.isNegative
        ? Duration.zero
        : local > clip.duration
        ? clip.duration
        : local;
    Duration offset;
    try {
      final stored = speedCurveForClip(clip);
      offset = stored == null
          ? Duration(
              microseconds: (clamped.inMicroseconds * clip.speed).round(),
            )
          : Duration(
              microseconds:
                  (stored.curve.timelineToSource(
                            clamped.inMicroseconds / 1e6,
                            stored.sourceSpan.inMicroseconds / 1e6,
                          ) *
                          1e6)
                      .round(),
            );
    } on Object {
      offset = Duration(
        microseconds: (clamped.inMicroseconds * clip.speed).round(),
      );
    }
    if (!clip.reversed) return clip.sourceIn + offset;
    // Reversed: local 0 shows the window end. Step one frame
    // back from the exact end so the still lands inside media.
    final asset = clip.mediaId == null ? null : _bin[clip.mediaId];
    final fps = asset?.probe.video?.fps ?? project.fps.toDouble();
    final frame = Duration(microseconds: (1e6 / fps).round());
    final instant = clip.sourceIn + clip.sourceDuration - offset - frame;
    return instant < clip.sourceIn ? clip.sourceIn : instant;
  }

  /// Freezes the selected clip on the frame under the playhead,
  /// or unfreezes it when already frozen (undoable). Duration
  /// and position are kept; frozen audio is silent.
  void toggleSelectedFreeze() {
    final clip = selectedClip;
    if (clip == null) {
      _setStatus('Select a clip to freeze.');
      notifyListeners();
      return;
    }
    if (clip.freezeFrame) {
      _session.execute(
        core.TransformProjectCommand(
          'Unfreeze ${clip.label}',
          (p) => p
              .copyWith(
                timeline: p.timeline.setClipFreezeFrame(clip.id, freeze: false),
              )
              .touched(_clock()),
        ),
      );
      _setStatus(
        '"${clip.label}" unfrozen; playback resumes from the '
        'held frame (undoable).',
      );
      notifyListeners();
      _refreshPreview();
      return;
    }
    final asset = clip.mediaId == null ? null : _bin[clip.mediaId];
    if (clip.mediaId != null && asset == null) {
      _setStatus(
        'Freeze rejected: media for "${clip.label}" is not in '
        'the bin (broken link). Re-import it first.',
      );
      notifyListeners();
      return;
    }
    if (asset != null && asset.kind == media.MediaKind.image) {
      _setStatus('Freeze rejected: "${clip.label}" is already a still image.');
      notifyListeners();
      return;
    }
    if (_playhead < clip.start || _playhead >= clip.end) {
      _setStatus(
        'Move the playhead inside "${clip.label}" to freeze '
        'that frame.',
      );
      notifyListeners();
      return;
    }
    final atSource = sourceInstantAt(clip, _playhead - clip.start);
    try {
      _session.execute(
        core.TransformProjectCommand(
          'Freeze ${clip.label}',
          (p) => p
              .copyWith(
                timeline: p.timeline.setClipFreezeFrame(
                  clip.id,
                  freeze: true,
                  atSource: atSource,
                ),
              )
              .touched(_clock()),
        ),
      );
    } on Object catch (e) {
      _setStatus('Freeze rejected: $e');
      notifyListeners();
      return;
    }
    _setStatus(
      'Froze "${clip.label}" on the playhead frame for its '
      'whole duration; its audio is silent (undoable).',
    );
    notifyListeners();
    _refreshPreview();
  }

  // --- markers ----------------------------------------------------------

  /// Adds a named marker at the playhead (undoable).
  void addMarkerAtPlayhead({String label = ''}) {
    var n = timeline.markers.length + 1;
    while (timeline.markers.any((m) => m.id == 'marker-$n')) {
      n++;
    }
    final marker = core.TimelineMarker(
      id: 'marker-$n',
      time: _playhead,
      label: label.trim().isEmpty ? 'Marker $n' : label.trim(),
    );
    _session.execute(
      core.TransformProjectCommand(
        'Add marker',
        (p) => p
            .copyWith(timeline: p.timeline.addMarker(marker))
            .touched(_clock()),
      ),
    );
    _setStatus(
      'Marker "${marker.label}" at '
      '${(_playhead.inMicroseconds / 1e6).toStringAsFixed(1)}s '
      '(undoable).',
    );
    notifyListeners();
  }

  /// Renames a marker (undoable); empty names are refused.
  void renameMarker(String markerId, String label) {
    final marker = timeline.markers.where((m) => m.id == markerId).firstOrNull;
    if (marker == null) return;
    if (label.trim().isEmpty) {
      _setStatus('Marker name must not be empty.');
      notifyListeners();
      return;
    }
    _session.execute(
      core.TransformProjectCommand(
        'Rename marker',
        (p) => p
            .copyWith(
              timeline: p.timeline.updateMarker(
                marker.copyWith(label: label.trim()),
              ),
            )
            .touched(_clock()),
      ),
    );
    _setStatus('Marker renamed to "${label.trim()}" (undoable).');
    notifyListeners();
  }

  /// Deletes a marker (undoable).
  void deleteMarker(String markerId) {
    final marker = timeline.markers.where((m) => m.id == markerId).firstOrNull;
    if (marker == null) return;
    _session.execute(
      core.TransformProjectCommand(
        'Delete marker',
        (p) => p
            .copyWith(timeline: p.timeline.removeMarker(markerId))
            .touched(_clock()),
      ),
    );
    _setStatus('Marker "${marker.label}" deleted (undoable).');
    notifyListeners();
  }

  /// Jumps the playhead to a marker.
  void jumpToMarker(String markerId) {
    final marker = timeline.markers.where((m) => m.id == markerId).firstOrNull;
    if (marker == null) return;
    setPlayhead(marker.time);
    _setStatus('Jumped to marker "${marker.label}".');
    notifyListeners();
  }

  /// Jumps to the next marker after the playhead (wraps to first).
  void jumpToNextMarker() {
    if (timeline.markers.isEmpty) {
      _setStatus('No markers yet; add one at the playhead.');
      notifyListeners();
      return;
    }
    final next = timeline.nextMarker(_playhead) ?? timeline.markers.first;
    jumpToMarker(next.id);
  }

  /// Jumps to the previous marker before the playhead (wraps).
  void jumpToPreviousMarker() {
    if (timeline.markers.isEmpty) {
      _setStatus('No markers yet; add one at the playhead.');
      notifyListeners();
      return;
    }
    final prev = timeline.previousMarker(_playhead) ?? timeline.markers.last;
    jumpToMarker(prev.id);
  }

  // --- beat markers (audio slice 3) --------------------------------
  //
  // Manual beat markers at the playhead plus classic-DSP beat
  // detection on the selected clip (spectral-flux onset +
  // autocorrelation tempo, beat_detection.dart — no AI). Detected
  // beats land as `kind: beat` markers in one undoable command
  // and record the tempo on the clip for beat-grid trim.

  /// Beat markers currently on the timeline, in time order.
  List<core.TimelineMarker> get beatMarkers => [
    for (final m in timeline.markers)
      if (m.isBeat) m,
  ];

  bool _detectingBeats = false;

  /// True while a beat-detection decode/analysis is running.
  bool get detectingBeats => _detectingBeats;

  /// Adds a beat marker at the playhead (undoable). For tapping
  /// along to music by ear; detected beats use the same marker
  /// kind with `beat-detected-` ids.
  void addBeatMarkerAtPlayhead() {
    var n = beatMarkers.length + 1;
    while (timeline.markers.any((m) => m.id == 'beat-$n')) {
      n++;
    }
    final marker = core.TimelineMarker(
      id: 'beat-$n',
      time: _playhead,
      label: 'Beat $n',
      colorArgb: 0xFF4ECDC4,
      kind: core.TimelineMarker.kindBeat,
    );
    _session.execute(
      core.TransformProjectCommand(
        'Add beat marker',
        (p) => p
            .copyWith(timeline: p.timeline.addMarker(marker))
            .touched(_clock()),
      ),
    );
    _setStatus(
      'Beat marker at '
      '${(_playhead.inMicroseconds / 1e6).toStringAsFixed(2)}s '
      '(undoable).',
    );
    notifyListeners();
  }

  /// Removes every beat marker (manual + detected) in one
  /// undoable command; ordinary markers stay.
  void clearBeatMarkers() {
    if (beatMarkers.isEmpty) {
      _setStatus('No beat markers to clear.');
      notifyListeners();
      return;
    }
    final count = beatMarkers.length;
    _session.execute(
      core.TransformProjectCommand('Clear beat markers', (p) {
        var tl = p.timeline;
        for (final m in p.timeline.markers.where((m) => m.isBeat)) {
          tl = tl.removeMarker(m.id);
        }
        return p.copyWith(timeline: tl).touched(_clock());
      }),
    );
    _setStatus('Cleared $count beat markers (undoable).');
    notifyListeners();
  }

  /// Moves the playhead to the nearest beat marker.
  void snapPlayheadToBeat() {
    final beats = beatMarkers;
    if (beats.isEmpty) {
      _setStatus(
        'No beat markers yet — add one at the playhead or detect '
        'beats on a music clip.',
      );
      notifyListeners();
      return;
    }
    var nearest = beats.first;
    for (final m in beats) {
      if ((m.time - _playhead).abs() < (nearest.time - _playhead).abs()) {
        nearest = m;
      }
    }
    setPlayhead(nearest.time);
    _setStatus(
      'Playhead snapped to beat at '
      '${(nearest.time.inMicroseconds / 1e6).toStringAsFixed(2)}s.',
    );
    notifyListeners();
  }

  /// Detects beats on the selected clip with classic DSP and
  /// places them as beat markers (one undoable command; previous
  /// *detected* markers are replaced, manual markers and manual
  /// beat markers stay). The clip's source window is decoded by
  /// the bundled FFmpeg; beat times map through trim/speed/
  /// reverse onto the timeline, and the detected tempo is
  /// recorded as the clip BPM for beat-grid trim. Silence, a
  /// steady pad or a low-confidence pulse is refused honestly —
  /// no markers are placed.
  Future<bool> detectBeatsOnSelectedClip() async {
    final clip = selectedClip;
    if (clip == null || clip.mediaId == null) {
      _setStatus('Select a music/audio clip first, then detect beats.');
      notifyListeners();
      return false;
    }
    final asset = _bin[clip.mediaId];
    if (asset == null || !asset.probe.hasAudio) {
      _setStatus('"${clip.label}" has no audio to analyse for beats.');
      notifyListeners();
      return false;
    }
    if (clip.freezeFrame || clip.sourceDuration <= Duration.zero) {
      _setStatus('"${clip.label}" plays no source audio window.');
      notifyListeners();
      return false;
    }
    _detectingBeats = true;
    _setStatus('Detecting beats on "${clip.label}" (classic DSP)…');
    notifyListeners();
    final dir = waveformCacheDir ?? Directory.systemTemp;
    final pcmPath = '${dir.path}/tongcut-beats-${clip.id}.pcm.part';
    try {
      await dir.create(recursive: true);
      final code = await gateway
          .runExport(
            beatDecodeArgs(
              asset.uri,
              pcmPath,
              start: clip.sourceIn,
              duration: clip.sourceDuration,
            ),
            totalDuration: Duration.zero,
          )
          .done;
      final pcmFile = File(pcmPath);
      if (code != 0 || !await pcmFile.exists()) {
        _setStatus(
          'Beat detection failed: FFmpeg could not decode '
          '"${clip.label}" (exit $code). No markers placed.',
        );
        return false;
      }
      final pcm = await pcmFile.readAsBytes();
      final result = detectBeats(pcm);
      if (result == null || result.confidence < beatConfidenceFloor) {
        _setStatus(
          'No steady beat found in "${clip.label}"'
          '${result == null ? '' : ' (confidence ${(result.confidence * 100).round()}%)'}'
          ' — nothing placed. Add beat markers manually at the '
          'playhead instead.',
        );
        return false;
      }
      // Map window-relative source beats onto the timeline.
      final sourceSeconds = clip.sourceDuration.inMicroseconds / 1e6;
      final placed = <Duration>[];
      for (final beat in result.beats) {
        final t = beat.inMicroseconds / 1e6;
        final offsetSeconds = clip.reversed
            ? (sourceSeconds - t) / clip.speed
            : t / clip.speed;
        final at =
            clip.start + Duration(microseconds: (offsetSeconds * 1e6).round());
        if (at >= clip.start && at <= clip.end) placed.add(at);
      }
      placed.sort();
      if (placed.length < 4) {
        _setStatus(
          'Detected tempo ${result.bpm.toStringAsFixed(1)} BPM but '
          'fewer than 4 beats land inside "${clip.label}" — '
          'nothing placed.',
        );
        return false;
      }
      final bpm = result.bpm;
      _session.execute(
        core.TransformProjectCommand('Detect beats', (p) {
          var tl = p.timeline;
          for (final m in p.timeline.markers.where(
            (m) => m.isBeat && m.id.startsWith('beat-detected-'),
          )) {
            tl = tl.removeMarker(m.id);
          }
          for (var i = 0; i < placed.length; i++) {
            tl = tl.addMarker(
              core.TimelineMarker(
                id: 'beat-detected-${i + 1}',
                time: placed[i],
                label: 'Beat ${i + 1}',
                colorArgb: 0xFF4ECDC4,
                kind: core.TimelineMarker.kindBeat,
              ),
            );
          }
          // Record the tempo on the clip for beat-grid trim.
          final located = tl.locateClip(clip.id);
          if (located != null) {
            final (track, current) = located;
            final updated = current.copyWith(
              properties: {
                ...current.properties,
                'musicBpm': bpm,
                'beatConfidence': result.confidence,
              },
            );
            tl = core.Timeline(
              tracks: [
                for (final t in tl.tracks)
                  if (t.id == track.id)
                    t.copyWith(
                      clips: [
                        for (final c in t.clips) c.id == clip.id ? updated : c,
                      ],
                    )
                  else
                    t,
              ],
              transitions: tl.transitions,
              markers: tl.markers,
            );
          }
          return p.copyWith(timeline: tl).touched(_clock());
        }),
      );
      _setStatus(
        'Detected ${placed.length} beats at '
        '${bpm.toStringAsFixed(1)} BPM on "${clip.label}" '
        '(confidence ${(result.confidence * 100).round()}%, '
        'classic DSP) — beat markers placed, BPM recorded, '
        'undoable.',
      );
      return true;
    } on Object catch (e) {
      _setStatus('Beat detection failed: $e. No markers placed.');
      return false;
    } finally {
      _detectingBeats = false;
      final pcmFile = File(pcmPath);
      if (await pcmFile.exists()) await pcmFile.delete();
      notifyListeners();
    }
  }

  /// Mute/solo/hidden flags on one track (undoable). Export and
  /// preview layers apply the same mute/solo/hidden rules.
  void setTrackFlags(String trackId, {bool? muted, bool? solo, bool? hidden}) {
    final track = timeline.tracks.where((t) => t.id == trackId).firstOrNull;
    if (track == null) return;
    _session.execute(
      core.TransformProjectCommand('Track settings', (p) {
        final current = p.timeline.tracks
            .where((t) => t.id == trackId)
            .firstOrNull;
        if (current == null) return p;
        return p
            .copyWith(
              timeline: p.timeline.updateTrack(
                current.copyWith(
                  muted: muted ?? current.muted,
                  solo: solo ?? current.solo,
                  hidden: hidden ?? current.hidden,
                ),
              ),
            )
            .touched(_clock());
      }),
    );
    final name = track.name.isEmpty ? track.type.name : track.name;
    _setStatus(
      '$name track updated (mute/solo/hidden apply to '
      'preview layers and the export mix).',
    );
    notifyListeners();
    _refreshPreview();
  }

  // --- preview / playback ----------------------------------------------

  void togglePlay() => _playing ? pause() : play();

  /// Starts playback: renders the preview-audio mix from the
  /// playhead (volume/fades/mute/solo honoured, see
  /// preview_audio.dart) and only then starts the playhead timer,
  /// so audio and playhead start together. A silent mix (nothing
  /// audible) or an unavailable player still plays the playhead,
  /// with [previewAudioStatus] saying so honestly.
  void play() {
    if (timeline.duration == Duration.zero) {
      _setStatus('Nothing to play yet — import a clip first.');
      notifyListeners();
      return;
    }
    if (_playhead >= timeline.duration) _playhead = Duration.zero;
    _playing = true;
    _startPreviewAudio();
    notifyListeners();
  }

  void pause() {
    _playing = false;
    _playTimer?.cancel();
    _playTimer = null;
    _previewAudioGeneration++;
    _previewAudioRestartTimer?.cancel();
    _previewAudioRender?.cancel();
    _previewAudioRender = null;
    unawaited(previewAudioPlayer.stop());
    unawaited(decoderTextureSession.dispose());
    if (_previewAudioState != PreviewAudioState.idle) {
      _previewAudioState = PreviewAudioState.idle;
      _previewAudioStatus =
          'Preview audio paused at ${_formatDuration(_playhead)}.';
    }
    notifyListeners();
  }

  void _startPlayTimer() {
    _playTimer?.cancel();
    _playTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      if (!_playing) return;
      // Edit while playing: the rendered mix no longer matches the
      // timeline. Hold the playhead, debounce the edit burst, then
      // re-render from the current playhead.
      if (!identical(timeline, _previewAudioTimeline)) {
        if (_previewAudioEditTicks == 0) {
          unawaited(previewAudioPlayer.stop());
          _previewAudioState = PreviewAudioState.rendering;
          _previewAudioStatus = 'Preview audio updating after edit…';
          notifyListeners();
        }
        if (++_previewAudioEditTicks >= 2) {
          _previewAudioEditTicks = 0;
          _startPreviewAudio();
        }
        return;
      }
      _previewAudioEditTicks = 0;
      final next = _playhead + const Duration(milliseconds: 250);
      if (next >= timeline.duration) {
        _playhead = timeline.duration;
        pause();
      } else {
        _playhead = next;
      }
      notifyListeners();
      _refreshPreview();
    });
  }

  /// Seek/edit while playing: stop the stale mix now, re-render
  /// from the new playhead after a short debounce (scrub bursts).
  void _schedulePreviewAudioRestart(String reason) {
    _previewAudioGeneration++;
    _previewAudioRender?.cancel();
    _previewAudioRender = null;
    _playTimer?.cancel();
    _playTimer = null;
    unawaited(previewAudioPlayer.stop());
    _previewAudioState = PreviewAudioState.rendering;
    _previewAudioStatus = 'Preview audio restarting after $reason…';
    _previewAudioRestartTimer?.cancel();
    _previewAudioRestartTimer = Timer(const Duration(milliseconds: 300), () {
      if (_playing && !_disposed) _startPreviewAudio();
    });
    notifyListeners();
  }

  Future<void> _startPreviewAudio() async {
    final generation = ++_previewAudioGeneration;
    _previewAudioTimeline = timeline;
    _previewAudioEditTicks = 0;
    final outputPath =
        '${Directory.systemTemp.path}/tongcut-preview-audio-'
        '${_clock().microsecondsSinceEpoch}-$generation.wav';
    final plan = planPreviewAudio(
      project: project,
      bin: _bin,
      from: _playhead,
      outputPath: outputPath,
    );
    if (plan.warnings.isNotEmpty) _warnings = plan.warnings;
    if (plan.isSilent) {
      _previewAudioState = PreviewAudioState.silent;
      _previewAudioStatus =
          'Preview silent: no audible clip from '
          '${_formatDuration(_playhead)} '
          '(muted/solo/hidden/no-audio rules applied).';
      if (_playing && !_disposed) _startPlayTimer();
      notifyListeners();
      return;
    }
    _previewAudioState = PreviewAudioState.rendering;
    _previewAudioStatus =
        'Rendering preview audio '
        '(${plan.segments.length} clip(s))…';
    notifyListeners();
    try {
      final run = gateway.runExport(plan.args, totalDuration: plan.duration);
      _previewAudioRender = run;
      final code = await run.done;
      if (generation != _previewAudioGeneration || !_playing || _disposed) {
        return;
      }
      if (code != 0) {
        throw PreviewAudioException('preview mix render failed (exit $code)');
      }
      await previewAudioPlayer.play(outputPath);
      if (generation != _previewAudioGeneration || !_playing || _disposed) {
        unawaited(previewAudioPlayer.stop());
        return;
      }
      final previous = _previewAudioFile;
      _previewAudioFile = outputPath;
      if (previous != null && previous != outputPath) {
        unawaited(File(previous).delete().catchError((_) => File(previous)));
      }
      _previewAudioState = PreviewAudioState.playing;
      _previewAudioStatus =
          'Preview audio playing via ${previewAudioPlayer.label} '
          '(${plan.segments.length} clip(s); volume/fades/mute/solo '
          'applied).';
    } on Exception catch (e) {
      if (generation != _previewAudioGeneration || !_playing || _disposed) {
        return;
      }
      _previewAudioState = PreviewAudioState.unavailable;
      _previewAudioStatus =
          'Preview audio unavailable: $e Playhead plays silently.';
    } finally {
      if (generation == _previewAudioGeneration) {
        _previewAudioRender = null;
      }
    }
    if (_playing && !_disposed) _startPlayTimer();
    notifyListeners();
  }

  bool _previewRenderInFlight = false;
  bool _previewRenderDirty = false;

  /// Single-flight preview refresh: every edit calls this
  /// fire-and-forget, and each render spawns an FFmpeg still.
  /// Without coalescing, a burst of edits (or the e2e proof's
  /// scripted edits) runs a dozen FFmpeg processes concurrently
  /// and starves the host — CI runners died with exit 143 /
  /// lost communication in e2e_proof while the same file passed
  /// locally. Now at most one render runs; edits during it mark
  /// dirty and exactly one trailing render picks up the latest
  /// state (generation checks inside still discard stale work).
  ///
  /// The descriptor/graph rebuild is NOT coalesced: it runs
  /// synchronously on every call, before the in-flight check, so
  /// [previewDescriptor]/[previewGraph]/[previewClipId] always
  /// describe the latest edit even while a frame render is still
  /// in flight (the trailing render may start much later — real
  /// async FFmpeg/codec work that a widget test's fake-time
  /// pumpAndSettle does not wait for, which left the descriptor
  /// describing the pre-edit graph). Only the FFmpeg frame
  /// rendering below stays single-flight.
  Future<void> _refreshPreview() async {
    _syncPreviewDescriptor();
    if (_previewRenderInFlight) {
      _previewRenderDirty = true;
      return;
    }
    _previewRenderInFlight = true;
    try {
      do {
        _previewRenderDirty = false;
        await _refreshPreviewOnce();
      } while (_previewRenderDirty && !_disposed);
    } finally {
      _previewRenderInFlight = false;
    }
  }

  /// Synchronously rebuilds the preview descriptor + graph for
  /// the clip under the playhead (or clears every preview field
  /// when there is none) and bumps the preview generation, so
  /// any frame render already in flight is stale and discards
  /// its result instead of overwriting this newer state. The
  /// descriptor compiles the same render graph export uses, at
  /// proxy scale — same graph hash, by construction. Pure Dart,
  /// no I/O: safe to run on every edit, unlike the frame render.
  /// Returns the generation + clip/asset the descriptor was
  /// built for, for [_refreshPreviewOnce].
  ({int generation, core.Clip? clip, media.ProbedMediaAsset? asset})
  _syncPreviewDescriptor() {
    final generation = ++_previewGeneration;
    final clip = clipAtPlayhead;
    final asset = clip?.mediaId == null ? null : _bin[clip!.mediaId];
    if (clip == null || asset == null) {
      _previewDescriptor = null;
      _previewFrame = null;
      _previewImage = null;
      _previewCpuFrame = null;
      _previewLut = null;
      _previewLuts = const {};
      _previewBackgroundImage = null;
      _previewGraph = null;
      _previewClipId = null;
      _previewTransitionFrame = null;
      _previewTextureId = null;
      _previewTexturePath = null;
      _previewFrameSource = null;
      unawaited(decoderTextureSession.dispose());
      return (generation: generation, clip: null, asset: null);
    }
    try {
      // Preview compiles the exact graph export will use (720p-tier
      // canvas), at proxy scale — same graph hash, by construction.
      final preset = presetForCanvas(project.canvas, fps: project.fps);
      final graph = graphForClip(
        project: project,
        clip: clip,
        asset: asset,
        canvasWidth: preset.width!,
        canvasHeight: preset.height!,
      );
      _previewDescriptor = buildPreviewDescriptor(
        graph,
        proxyScale: previewProxyScale,
      );
      _previewGraph = graph;
    } catch (_) {
      _previewDescriptor = null;
      _previewGraph = null;
    }
    _previewClipId = clip.id;
    return (generation: generation, clip: clip, asset: asset);
  }

  /// Renders the preview frame for the clip under the playhead.
  /// Rebuilds the descriptor/graph at its start (rather than
  /// reusing the wrapper's synchronous build) so the frame
  /// render always works from a graph built for its own
  /// generation and the state as of render start; the rebuild
  /// is pure Dart and descriptor/graph are swapped together
  /// with no await between them. If a newer edit rebuilds them
  /// mid-render, the generation bump makes every post-await
  /// check below discard this render before it can assign a
  /// frame, clear the newer graph, or relabel the frame source.
  Future<void> _refreshPreviewOnce() async {
    final (:generation, :clip, :asset) = _syncPreviewDescriptor();
    if (clip == null || asset == null) return;
    final local = _playhead - clip.start;
    // One mapping for speed curve / reverse / freeze, shared
    // with freeze-at-playhead (sourceInstantAt).
    final sourceTime = sourceInstantAt(clip, local);
    // Decoder-texture selection: hardware texture only for a
    // visually-identity graph on a platform that implements it;
    // otherwise the FFmpeg still feeds the shader, reason stated
    // (frame_source.dart). A transition blend needs both clips'
    // frames, so it always takes the still path.
    var decision = _previewGraph == null
        ? const PreviewFrameSourceDecision(
            PreviewFrameSourceKind.ffmpegStillShader,
            'Preview graph unavailable; FFmpeg still frame shown.',
          )
        : selectPreviewFrameSource(
            platform: previewPlatform,
            decoderTextureAvailable: decoderTextureImplementedFor(
              previewPlatform,
            ),
            graph: _previewGraph!,
          );
    // Mask/chroma/range effects live outside the base graph; a
    // raw decoder texture would show the un-effected clip.
    if (decision.usesDecoderTexture && !previewShaderEffects.isIdentity) {
      decision = const PreviewFrameSourceDecision(
        PreviewFrameSourceKind.ffmpegStillShader,
        'FFmpeg still → shader: mask/chroma/range effect active, '
        'a decoder texture cannot apply it (preview = export).',
      );
    }
    if (decision.usesDecoderTexture && transitionAtPlayhead != null) {
      decision = const PreviewFrameSourceDecision(
        PreviewFrameSourceKind.ffmpegStillShader,
        'FFmpeg still → preview: transition blend needs both '
        'clips\' frames, not one decoder texture.',
      );
    }
    // Preview reads the generated proxy when the toggle is on and
    // one is ready; otherwise the original. Export never does.
    final previewPath = proxyManager.previewPathFor(
      asset,
      proxyEnabled: _proxyEditingEnabled,
    );
    if (decision.usesDecoderTexture) {
      try {
        if (_previewTextureId != null && _previewTexturePath == previewPath) {
          await decoderTextureSession.seek(sourceTime);
        } else {
          final handle = await decoderTextureSession.open(
            previewPath,
            sourceTime,
          );
          if (generation != _previewGeneration || _disposed) return;
          _previewTextureId = handle.textureId;
          _previewTexturePath = previewPath;
        }
        if (generation != _previewGeneration || _disposed) return;
        _previewFrameSource = decision;
        _previewFrame = null;
        _previewImage = null;
        _previewCpuFrame = null;
        _previewLut = null;
        _previewLuts = const {};
        _previewBackgroundImage = null;
        _previewTransitionFrame = null;
        if (!_disposed) notifyListeners();
        return;
      } on DecoderTextureException catch (e) {
        if (generation != _previewGeneration || _disposed) return;
        _previewTextureId = null;
        _previewTexturePath = null;
        decision = PreviewFrameSourceDecision(
          PreviewFrameSourceKind.ffmpegStillShader,
          'Decoder texture failed (${e.message}); FFmpeg still '
          '→ shader fallback.',
        );
      }
    } else if (_previewTextureId != null) {
      _previewTextureId = null;
      _previewTexturePath = null;
      unawaited(decoderTextureSession.dispose());
    }
    // Graphs the GPU shader cannot honour within tolerance
    // (canvas+motion, missing LUT/background data, text,
    // library effects, ...) render
    // the still through the identical export graph with FFmpeg
    // instead, labelled — never a faked shader approximation.
    // Advanced grades, grain, denoise (bilateral model),
    // green/blue despill incl. expand (exact, slice A) and
    // canvas blur/image backgrounds are live in the shader.
    // Slice H: library stacks the shader carries (point /
    // single-spatial, <= 4 ops) preview live; temporal or
    // oversized stacks keep the labelled graph still.
    final aspect = project.canvas.height > 0
        ? project.canvas.width / project.canvas.height
        : 16 / 9;
    bool stackNeedsGraphStill(core.Clip? stackClip) {
      if (stackClip == null) return false;
      final stack = libraryEffectsForClipOrEmpty(stackClip);
      return stack.isNotEmpty &&
          libraryPreviewOpsForStack(stack, aspect: aspect) == null;
    }

    var rangeNeedsGraphStill = false;
    for (final track in project.timeline.tracks) {
      if (track.type != core.TrackType.effect || track.hidden) continue;
      final rangeClip = track.clipAt(_playhead);
      if (rangeClip != null &&
          (stackNeedsGraphStill(rangeClip) ||
              hasPluginEffects(rangeClip) ||
              layerAnimationForClipOrNone(rangeClip).isActive)) {
        rangeNeedsGraphStill = true;
      }
    }
    final canvasNeedsGraphStill =
        (!project.canvas.transformIsIdentity &&
            motionNodeForClip(clip) != null) ||
        stackNeedsGraphStill(clip) ||
        hasPluginEffects(clip) ||
        rangeNeedsGraphStill;
    // Load every grade LUT (clip + adjustment layers) and the
    // canvas background image before the routing decision: the
    // baked shader grade is built from them, and a missing LUT
    // must route to the graph still, never show ungraded.
    final gradeForLut = colourGradeFor(clip);
    final activeLayersForLut = previewShaderEffects.adjustmentLayers;
    final luts = <String, colour.CubeLut>{};
    for (final grade in [
      gradeForLut,
      for (final layer in activeLayersForLut) layer.grade,
    ]) {
      if (!grade.hasLut || luts.containsKey(grade.lutPath)) continue;
      final parsed = await loadGradeLut(grade);
      if (generation != _previewGeneration || _disposed) return;
      if (parsed != null) luts[grade.lutPath!] = parsed;
    }
    ui.Image? backgroundImage;
    final bgImagePath = project.canvas.backgroundImagePath;
    if (project.canvas.backgroundKind == core.CanvasBackgroundKind.image &&
        bgImagePath != null) {
      try {
        final bytes = await File(bgImagePath).readAsBytes();
        final codec = await ui.instantiateImageCodec(bytes);
        final info = await codec.getNextFrame();
        backgroundImage = info.image;
      } on Object {
        backgroundImage = null;
      }
      if (generation != _previewGeneration || _disposed) return;
    }
    _previewLuts = luts;
    _previewBackgroundImage = backgroundImage;
    _previewLut =
        (gradeForLut.hasLut ? luts[gradeForLut.lutPath] : null) ??
        (activeLayersForLut.isEmpty
            ? null
            : luts[activeLayersForLut.first.grade.lutPath]);
    GpuPreviewProgram? previewProgram;
    if (_previewGraph != null) {
      try {
        previewProgram = buildGpuPreviewProgram(
          _previewGraph!,
          timeSeconds: previewLocalSeconds,
          effects: previewShaderEffects,
          lutsByPath: luts,
          backgroundImageWidth: backgroundImage?.width ?? 0,
          backgroundImageHeight: backgroundImage?.height ?? 0,
          wholeFramePost: previewWholeFramePost,
        );
      } on Object {
        previewProgram = null;
      }
    }
    final shaderCannotHonour =
        previewProgram != null &&
        !previewProgram.supported &&
        !previewProgram.cpuCanHonour;
    if ((canvasNeedsGraphStill || shaderCannotHonour) &&
        _previewGraph != null) {
      final graph = _previewGraph!;
      final target =
          _previewDescriptor?.target ??
          RenderTarget(graph.canvas.width, graph.canvas.height);
      final stillGraph = RenderGraph(
        source: SourceClip(
          inputPath: previewPath,
          width: graph.source.width,
          height: graph.source.height,
          duration: graph.source.duration,
          sourceIn: graph.source.sourceIn,
          hasAudio: false,
          fps: graph.source.fps,
          timelineDuration: graph.source.timelineDuration,
          reversed: graph.source.reversed,
          freezeFrame: graph.source.freezeFrame,
        ),
        canvas: graph.canvas,
        nodes: graph.nodes,
      );
      try {
        final compiled = compileGraph(stillGraph, target);
        // The still is sought by clip-local timeline seconds, so
        // the graph needs the same speed retime export inserts:
        // after the chunked reverse when reversed, else on the
        // trim chain. Without it a sped/reversed clip's still
        // would show the wrong instant.
        var compiledFilter = compiled.filterComplex;
        try {
          final stored = speedCurveForClip(clip);
          final retime = clip.freezeFrame
              ? null
              : stored != null
              ? speedCurveSetptsFilter(stored)
              : clip.speed != 1.0
              ? 'setpts=(PTS-STARTPTS)/${formatFilterNumber(clip.speed)}'
              : null;
          if (retime != null && clip.reversed) {
            compiledFilter = compiledFilter.replaceFirst(
              '[revdone]setpts=PTS-STARTPTS',
              '[revdone]$retime',
            );
          } else if (retime != null) {
            compiledFilter = compiledFilter.replaceFirst(
              'setpts=PTS-STARTPTS',
              retime,
            );
          }
        } on Object {
          // Unreadable curve: export refuses; the still keeps
          // the unretimed graph and the label says so via the
          // unsupported reasons.
        }
        final bgPath = project.canvas.backgroundImagePath;
        var filter =
            bgPath != null &&
                project.canvas.backgroundKind == core.CanvasBackgroundKind.image
            ? '[1:v]${canvasImageBackgroundFilter(graph.canvas, target)}'
                  '[canvasbg];$compiledFilter'
            : compiledFilter;
        // Mask/chroma/range post chain (export order) after the
        // base graph; mask/chroma reveal the canvas background.
        final post = previewGraphStillPostFilters(
          project,
          _playhead,
          width: target.width,
          height: target.height,
        );
        if (post.filters.isNotEmpty ||
            post.revealBackground ||
            post.adjustmentFragments.isNotEmpty) {
          final raw = filter.replaceAll('[vout]', '[vstillraw]');
          final postChain = post.filters.join(',');
          if (post.revealBackground) {
            final bg = project.canvas.backgroundColorArgb & 0xFFFFFF;
            filter =
                '$raw;[vstillraw]'
                '${postChain.isEmpty ? 'format=rgba' : postChain}'
                '[vstillfg];color=c=0x${bg.toRadixString(16).padLeft(6, '0')}'
                ':s=${target.width}x${target.height},format=rgba[vstillbg];'
                '[vstillbg][vstillfg]overlay=0:0,format=rgba[vout]';
          } else if (postChain.isNotEmpty) {
            filter = '$raw;[vstillraw]$postChain,format=rgba[vout]';
          } else {
            filter = raw.replaceAll('[vstillraw]', '[vout]');
          }
          // Adjustment layers: identical split/blend fragments
          // export compiles, chained after the linear post
          // filters (labels adj<i>in/adj<i>out from the planner).
          if (post.adjustmentFragments.isNotEmpty) {
            filter = filter.replaceAll('[vout]', '[adj0in]');
            final fragmentCount =
                RegExp(r'\[adj(\d+)out\]')
                    .allMatches(post.adjustmentFragments.join(';'))
                    .map((m) => int.parse(m.group(1)!))
                    .fold(0, (a, b) => a > b ? a : b) +
                1;
            filter = '$filter;${post.adjustmentFragments.join(';')}'.replaceAll(
              '[adj${fragmentCount - 1}out]',
              '[vout]',
            );
            for (var i = 1; i < fragmentCount; i++) {
              filter = filter.replaceAll('[adj${i - 1}out]', '[adj${i}in]');
            }
          }
        }
        final localSeconds = local.inMicroseconds / 1e6;
        final graphCacheKey = PreviewStillCache.graphKey(
          filter,
          previewPath,
          localSeconds,
        );
        var frame = previewStillCache.get(graphCacheKey);
        frame ??= await gateway.extractGraphFrame([
          '-v',
          'error',
          '-i',
          previewPath,
          if (bgPath != null &&
              project.canvas.backgroundKind ==
                  core.CanvasBackgroundKind.image) ...[
            '-loop',
            '1',
            '-i',
            bgPath,
          ],
          '-filter_complex',
          filter,
          '-map',
          '[vout]',
          '-ss',
          localSeconds.toStringAsFixed(3),
          '-frames:v',
          '1',
          '-f',
          'image2',
          '-vcodec',
          'png',
          '-',
        ]);
        previewStillCache.put(graphCacheKey, frame);
        if (generation != _previewGeneration || _disposed) return;
        _previewFrame = frame;
        _previewImage = null;
        _previewCpuFrame = null;
        _previewLut = null;
        _previewLuts = const {};
        _previewBackgroundImage = null;
        _previewTransitionFrame = null;
        // Stage shows the graph still (Image.memory), not the
        // shader over a raw frame.
        _previewGraph = null;
        _previewFrameSource = PreviewFrameSourceDecision(
          PreviewFrameSourceKind.ffmpegStillShader,
          frame == null
              ? 'Preview frame could not be rendered by FFmpeg '
                    'graph still; export graph is unchanged.'
              : 'FFmpeg graph still (preview = export): '
                    '${previewProgram?.unsupportedReasons.join('; ') ?? (libraryEffectsForClipOrEmpty(clip).isNotEmpty || hasPluginEffects(clip) || rangeNeedsGraphStill ? 'effect library / plugin / animated range effect' : 'canvas ${project.canvas.backgroundKind.name} background / transform')}',
        );
        if (!_disposed) notifyListeners();
        return;
      } on Object {
        // Fall through to the shader still path; the shader
        // program itself reports the limitation honestly.
      }
    }
    _previewFrameSource = decision;
    final frame = await _extractRawStill(previewPath, sourceTime);
    if (generation != _previewGeneration || _disposed) return;
    _previewFrame = frame;
    // N4b transition blend: incoming clip's frame at the same
    // elapsed point the export xfade would show.
    _previewTransitionFrame = null;
    final activeTransition = transitionAtPlayhead;
    if (activeTransition != null) {
      final toAsset = activeTransition.to.mediaId == null
          ? null
          : _bin[activeTransition.to.mediaId];
      if (toAsset != null) {
        final elapsed =
            _playhead -
            (activeTransition.to.start -
                Duration(
                  microseconds:
                      (activeTransition.instance.durationSeconds * 1e6).round(),
                ));
        final toFrame = await _extractRawStill(
          proxyManager.previewPathFor(
            toAsset,
            proxyEnabled: _proxyEditingEnabled,
          ),
          activeTransition.to.sourceIn + elapsed,
        );
        if (generation != _previewGeneration || _disposed) return;
        _previewTransitionFrame = toFrame;
      }
    }
    _previewImage = null;
    _previewCpuFrame = null;
    _previewLut = null;
    _previewLuts = const {};
    _previewBackgroundImage = null;
    if (frame != null) {
      try {
        final codec = await ui.instantiateImageCodec(frame);
        final info = await codec.getNextFrame();
        if (generation != _previewGeneration || _disposed) return;
        _previewImage = info.image;
        // CPU pixels for the honest fallback when the shader
        // cannot load: advanced grade / adjustment layers /
        // motion graphs (the shader is the primary path now).
        final grade = colourGradeFor(clip);
        final activeLayers = previewShaderEffects.adjustmentLayers;
        if (grade.hasAdvanced ||
            activeLayers.isNotEmpty ||
            motionNodeForClip(clip) != null) {
          final data = await info.image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          if (generation != _previewGeneration || _disposed) return;
          if (data != null) {
            _previewCpuFrame = RgbaImage(
              info.image.width,
              info.image.height,
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            );
          }
          if (generation != _previewGeneration || _disposed) return;
        }
      } catch (_) {
        _previewImage = null; // stage falls back to the raw frame
        _previewCpuFrame = null;
        _previewLut = null;
        _previewLuts = const {};
        _previewBackgroundImage = null;
      }
    }
    if (!_disposed) notifyListeners();
  }

  String? get previewClipId => _previewClipId;

  /// Incoming clip's frame while the playhead is inside a
  /// transition window (N4b), for the preview-stage blend.
  Uint8List? get previewTransitionFrame => _previewTransitionFrame;

  /// Clip-local playhead seconds for the preview clip (motion
  /// keyframes resolve at this instant in the shader/CPU preview).
  double get previewLocalSeconds {
    final clip = clipAtPlayhead;
    if (clip == null) return 0;
    final local = _playhead - clip.start;
    return (local.isNegative ? Duration.zero : local).inMicroseconds / 1e6;
  }

  /// Transition active at the playhead (last [duration] of the
  /// outgoing clip, matching the export xfade offset), with eased
  /// progress, or null outside a transition window.
  ({
    motion.TransitionInstance instance,
    double progress,
    core.Clip from,
    core.Clip to,
  })?
  get transitionAtPlayhead {
    final track = videoTrack;
    if (track == null || track.hidden) return null;
    for (final transition in timeline.transitions) {
      final from = track.clipById(transition.fromClipId);
      final to = track.clipById(transition.toClipId);
      if (from == null || to == null) continue;
      final motion.TransitionInstance? instance;
      try {
        instance = transitionInstanceFor(transition);
      } on Object {
        continue;
      }
      if (instance == null) continue;
      final start = to.start - transition.duration;
      if (_playhead >= start && _playhead < to.start) {
        final elapsed = (_playhead - start).inMicroseconds / 1e6;
        return (
          instance: instance,
          progress: instance.progressAt(elapsed),
          from: from,
          to: to,
        );
      }
    }
    return null;
  }

  /// Layers export composites at the playhead (J1 preview parity):
  /// base + overlay/text/audio in paint/mix order, same rules as
  /// the export planner.
  List<CompositeLayer> get previewLayers => previewLayersAt(project, _playhead);

  // --- export ------------------------------------------------------------

  /// Checks [preset] against the real encoder probe. Unknown probe
  /// stays a warning (tongcut_export rule), never an OK. The probe
  /// itself is cached: the export dialog re-checks on every
  /// selection change and must not spawn FFmpeg per tap.
  Future<CapabilityReport> checkCapability(ExportPreset preset) async {
    final probe = _encoderProbe ??= await gateway.probeEncoders();
    _capability = const CapabilityChecker().check(preset, probe);
    notifyListeners();
    return _capability!;
  }

  /// Preset for the export dialog's selection, shaped to the
  /// project canvas (N5a: resolution/fps/codec/container).
  ExportPreset presetForExport({
    ResolutionTier tier = ResolutionTier.p720,
    int? fps,
    VideoCodec videoCodec = VideoCodec.h264,
    ExportContainer container = ExportContainer.mp4,
    int audioBitrateKbps = 192,
  }) {
    return presetForCanvas(
      project.canvas,
      tier: tier,
      fps: fps ?? project.fps,
      videoCodec: videoCodec,
      container: container,
      audioBitrateKbps: audioBitrateKbps,
    );
  }

  /// Timeline duration, for export size estimates.
  Duration get exportDuration => timeline.duration;

  /// Enqueues [requests] as a background batch and returns
  /// immediately: jobs run one at a time (maxConcurrent 1 — heat/
  /// memory), in order, from a snapshot of the project + media bin
  /// taken now, so the user can keep editing while they encode.
  /// Each request is capability-checked before queueing; a
  /// refused item is reported in the result (never silently
  /// dropped) and does not block the rest of the batch. Duplicate
  /// output paths are refused the same way.
  Future<ExportEnqueueResult> enqueueExports(
    List<ExportQueueRequest> requests,
  ) async {
    if (_playing) pause();
    final jobs = <ExportJob>[];
    final refusals = <String>[];
    if (requests.isEmpty) {
      return const ExportEnqueueResult(
        jobs: [],
        refusals: ['Nothing to export.'],
      );
    }
    // Slice 11: missing/changed media refuses export honestly,
    // listing every file — never a silent placeholder encode.
    final missing = missingMedia;
    final changed = changedMedia;
    if (missing.isNotEmpty || changed.isNotEmpty) {
      final message =
          'Export refused: '
          '${missing.isNotEmpty ? '${missing.length} media file(s) missing (${missing.map((h) => h.label).join('; ')}). Relink them first. ' : ''}'
          '${changed.isNotEmpty ? '${changed.length} media file(s) changed on disk (${changed.map((h) => h.label).join('; ')}). Accept or relink them first.' : ''}';
      _setStatus(message);
      _notifyExport();
      return ExportEnqueueResult(jobs: const [], refusals: [message]);
    }
    // Slice E: iOS text burn-in no longer refuses here. The
    // bundled iOS FFmpeg still has no drawtext filter, but the
    // planner pre-renders text/caption/word-sticker segments as
    // overlay PNGs for gateways without drawtext
    // (TextBurnInMode.prerenderedOverlay), so the export graph
    // contains no drawtext on iOS. The old refusal (PR #152:
    // drawtext graph hung the in-process front-end) is retired.
    // Fail closed: export inputs must be originals, never a
    // generated proxy / proxy-cache file.
    try {
      proxyManager.assertExportUsesOriginals(_bin.values);
    } on StateError catch (e) {
      _setStatus(e.message);
      _notifyExport();
      return ExportEnqueueResult(jobs: const [], refusals: [e.message]);
    }
    // Snapshot: project is immutable (edits replace it), the bin
    // map is copied. Queued jobs encode this state even if the
    // user keeps editing — labelled in the queue panel.
    final snapshotProject = project;
    final snapshotBin = Map<String, media.ProbedMediaAsset>.of(_bin);
    for (final request in requests) {
      final preset = request.preset;
      final path = _pathWithContainerExtension(
        request.finalOutputPath,
        preset.container,
      );
      if (request.coverAt != null && !preset.isImage) {
        refusals.add('${preset.label}: cover export needs a PNG/JPEG preset.');
        continue;
      }
      if (request.coverAt == null && preset.isImage) {
        refusals.add('${preset.label}: cover preset needs a cover frame time.');
        continue;
      }
      _setStatus('Checking encoder capability for ${preset.label}…');
      final capability = await checkCapability(preset);
      if (!capability.canExport) {
        refusals.add(
          '${preset.label} refused: '
          '${capability.issues.map((i) => i.message).join(' ')}',
        );
        continue;
      }
      final job = ExportJob(
        id: 'export-${++_jobCounter}',
        preset: preset,
        inputPath:
            snapshotProject.timeline.tracks
                .where((t) => t.type == core.TrackType.video)
                .firstOrNull
                ?.clips
                .firstOrNull
                ?.mediaId ??
            '',
        finalOutputPath: path,
      );
      try {
        exportQueue.enqueue(job);
      } on ArgumentError catch (e) {
        refusals.add('${preset.label} refused: ${e.message}');
        continue;
      }
      _queuedExports[job.id] = _QueuedExport(
        job: job,
        project: snapshotProject,
        bin: snapshotBin,
        coverAt: request.coverAt,
      );
      jobs.add(job);
    }
    if (jobs.isNotEmpty) {
      _setStatus(
        jobs.length == 1
            ? 'Export queued: ${jobs.single.preset.label} → '
                  '${jobs.single.finalOutputPath}. '
                  'It runs in the background — keep editing.'
            : '${jobs.length} exports queued (batch). They run one '
                  'at a time in the background — keep editing.',
      );
      unawaited(
        exportBackgroundKeeper.start(
          jobs.length == 1
              ? 'Exporting video'
              : 'Exporting ${jobs.length} files',
        ),
      );
      _persistExportQueue();
      unawaited(_pumpExportQueue());
    } else if (refusals.isNotEmpty) {
      _setStatus('Export refused: ${refusals.join(' ')}');
    }
    _notifyExport();
    return ExportEnqueueResult(jobs: jobs, refusals: refusals);
  }

  /// Gallery variant of [enqueueExports]: output paths are built
  /// in the app-private exports directory (mobile), and finished
  /// files publish to gallery/Photos (covers as photos). Each
  /// item's [suffix] keeps batch filenames distinct and honest
  /// (e.g. `-1080p`, `-cover`).
  Future<ExportEnqueueResult> enqueueGalleryExports(
    List<({ExportPreset preset, String suffix, Duration? coverAt})> items,
  ) async {
    final bridge = nativeBridge;
    if (bridge == null) {
      const message = 'Gallery export is not available on this platform.';
      _setStatus(message);
      _notifyExport();
      return const ExportEnqueueResult(jobs: [], refusals: [message]);
    }
    final exportsDir = await bridge.exportsDir();
    Directory(exportsDir).createSync(recursive: true);
    final stamp = _clock().toUtc().toIso8601String().replaceAll(
      RegExp(r'[:.]'),
      '-',
    );
    return enqueueExports([
      for (final item in items)
        ExportQueueRequest(
          preset: item.preset,
          finalOutputPath:
              '$exportsDir/tongcut-$stamp${item.suffix}.'
              '${item.preset.container.extension}',
          coverAt: item.coverAt,
        ),
    ]);
  }

  /// Exports the timeline to [finalOutputPath] via the export
  /// queue and waits for that one job: encode to the job's temp
  /// path, promote only on success, delete the partial on
  /// failure/cancel. Returns true on success. (The dialog now
  /// enqueues in the background instead of awaiting; this stays
  /// for callers/tests that need the result.)
  Future<bool> exportTo({
    required String finalOutputPath,
    ResolutionTier tier = ResolutionTier.p720,

    /// Full preset from the export dialog (N5a). When null, the
    /// canvas-shaped H.264 MP4 at [tier] is used, as before.
    ExportPreset? preset,
  }) async {
    preset ??= presetForCanvas(project.canvas, tier: tier, fps: project.fps);
    final result = await enqueueExports([
      ExportQueueRequest(preset: preset, finalOutputPath: finalOutputPath),
    ]);
    if (result.jobs.isEmpty) return false;
    return _queuedExports[result.jobs.single.id]!.done.future;
  }

  /// Mobile export entry point: encode into the app-private
  /// exports directory, then publish the finished file to the
  /// gallery (Android Movies/TongCut, iOS Photos). No broad
  /// storage permission and no user-typed path.
  Future<bool> exportToGallery({
    ResolutionTier tier = ResolutionTier.p720,
    ExportPreset? preset,
  }) async {
    preset ??= presetForCanvas(project.canvas, tier: tier, fps: project.fps);
    final result = await enqueueGalleryExports([
      (preset: preset, suffix: '', coverAt: null),
    ]);
    if (result.jobs.isEmpty) return false;
    return _queuedExports[result.jobs.single.id]!.done.future;
  }

  /// True while any export job is queued/running/paused.
  bool get exportQueueActive => exportQueue.hasActiveWork;

  /// Overall queue progress 0..1 (completed count as 1,
  /// cancelled excluded — tongcut_export rule).
  double get exportOverallProgress => exportQueue.overallProgress;

  /// Cover instant for a cover job, else null (queue panel label).
  Duration? coverAtForJob(String jobId) => _queuedExports[jobId]?.coverAt;

  /// Honest background guarantee for this platform (queue panel).
  String get exportBackgroundLabel => exportBackgroundKeeper.label;

  /// True when the RUNNING job can really be paused on this
  /// platform (child-process SIGSTOP). Queued jobs can be held
  /// everywhere; the panel labels the difference.
  bool get runningExportPauseSupported => gateway.exportPauseSupported;

  /// Sequential queue pump: one encode at a time, in enqueue
  /// order (priority/FIFO in the model). A paused running job
  /// keeps its slot — its encoder process is suspended, not
  /// gone — so nothing else starts until it resumes/finishes.
  Future<void> _pumpExportQueue() async {
    if (_exportPumpRunning) return;
    _exportPumpRunning = true;
    try {
      while (!_disposed) {
        if (_activeExport != null) break;
        final started = exportQueue.startNext();
        if (started.isEmpty) break;
        final entry = _queuedExports[started.first.id];
        if (entry == null) break;
        _activeExport = entry;
        _activeJob = entry.job;
        _notifyExport();
        await _runQueuedExport(entry);
        _activeExport = null;
        _activeRun = null;
      }
    } finally {
      _exportPumpRunning = false;
      if (!exportQueue.hasActiveWork) {
        unawaited(exportBackgroundKeeper.stop());
      }
      if (!_disposed) _notifyExport();
    }
  }

  Future<void> _runQueuedExport(_QueuedExport entry) async {
    final job = entry.job;
    final preset = job.preset;
    String? fontWarning;
    var beautyWarnings = const <String>[];
    final ExportPlan plan;
    try {
      // K2: install the bundled OFL font pack to a real directory
      // so drawtext gets fontfile= paths (Android FFmpeg has no
      // fontconfig/system fonts). Failure is a warning, not a
      // refusal: the planner then falls back with its own warning.
      var bundledFontPaths = const <String, String>{};
      final needsFonts = entry.project.timeline.tracks.any(
        (t) =>
            (t.type == core.TrackType.text ||
                t.type == core.TrackType.caption ||
                t.type == core.TrackType.sticker) &&
            t.clips.any((c) => (c.text ?? '').trim().isNotEmpty),
      );
      if (needsFonts) {
        try {
          final bridge = nativeBridge;
          final fontsDir = bridge != null
              ? '${await bridge.appFilesDir()}/fonts'
              : '${Directory.systemTemp.path}/tongcut-fonts';
          bundledFontPaths = await installBundledFonts(fontsDir);
        } on Exception catch (e) {
          fontWarning = 'Bundled font pack install failed: $e';
        }
      }
      // SVG shape stickers: rasterise the bundled own artwork
      // in-app to transparent PNGs for the planner's FFmpeg
      // `overlay` inputs. Fail closed: a shape that cannot load
      // or parse refuses the export instead of silently dropping
      // the sticker layer.
      final stickerPngPaths = <String, String>{};
      for (final track in entry.project.timeline.tracks) {
        if (track.type != core.TrackType.sticker || track.hidden) continue;
        for (final clip in track.clips) {
          final shapeId = clip.properties['stickerShapeId'];
          if (shapeId is! String || shapeId.isEmpty) continue;
          final bridge = nativeBridge;
          final dir = bridge != null
              ? '${await bridge.appFilesDir()}/stickers'
              : '${Directory.systemTemp.path}/tongcut-stickers';
          Directory(dir).createSync(recursive: true);
          final path = '$dir/${clip.id}-$shapeId.png';
          final png = await rasterizeSvgStickerPng(
            await loadSvgSticker(shapeId),
          );
          await File(path).writeAsBytes(png, flush: true);
          stickerPngPaths[clip.id] = path;
        }
      }
      // Animated stickers: rasterise one transparent PNG per
      // export frame from the same frame-at-time math the preview
      // paints, for the planner's image2 `overlay` input. Fail
      // closed: a sticker that cannot load/parse, or a clip too
      // long to rasterise, refuses the export instead of silently
      // dropping the layer or burning a static frame.
      final animatedStickerSequences = <String, AnimatedStickerSequenceInput>{};
      for (final track in entry.project.timeline.tracks) {
        if (track.type != core.TrackType.sticker || track.hidden) continue;
        for (final clip in track.clips) {
          final animId = clip.properties['stickerAnimId'];
          if (animId is! String || animId.isEmpty) continue;
          final sticker = await loadAnimatedSticker(animId);
          final loopMode = AnimStickerLoopMode.tryParse(
            clip.properties['stickerAnimLoop'],
          );
          final frames = await rasterizeAnimatedStickerSequence(
            sticker,
            clipDuration: clip.duration,
            fps: preset.fps,
            loopMode: loopMode,
          );
          final bridge = nativeBridge;
          final baseDir = bridge != null
              ? '${await bridge.appFilesDir()}/stickers'
              : '${Directory.systemTemp.path}/tongcut-stickers';
          final dir = Directory('$baseDir/${clip.id}-$animId');
          if (dir.existsSync()) dir.deleteSync(recursive: true);
          dir.createSync(recursive: true);
          for (var i = 0; i < frames.length; i++) {
            await File('${dir.path}/frame-${i.toString().padLeft(4, '0')}.png')
                .writeAsBytes(frames[i], flush: true);
          }
          animatedStickerSequences[clip.id] = AnimatedStickerSequenceInput(
            patternPath: '${dir.path}/frame-%04d.png',
            fps: preset.fps,
            frameCount: frames.length,
          );
        }
      }
      // Slice 18: beauty pre-render on-device before planning.
      // Detector unavailable / over-cap clips keep the planner's
      // saved-not-applied warning; mid-render failure throws
      // StateError and refuses the export (caught below).
      final beautyWork = Directory(
        '${Directory.systemTemp.path}/tongcut-beauty-${job.id}',
      );
      final beautyResult = await prerenderBeautyClips(
        project: entry.project,
        bin: entry.bin,
        gateway: gateway,
        workDir: beautyWork,
        detector: beautyDetector,
        onStatus: (status) {
          _setStatus(status);
          _notifyExport();
        },
      );
      beautyWarnings = beautyResult.warnings;
      // Slice I: cutout effects segmentation pre-render on
      // the beauty result (base clips only); unrenderable
      // cutouts keep the planner's named refusal.
      final cutoutResult = await prerenderBodyCutoutClips(
        project: beautyResult.project,
        bin: beautyResult.bin,
        gateway: gateway,
        workDir: Directory(
          '${Directory.systemTemp.path}/tongcut-cutout-${job.id}',
        ),
        onStatus: (status) {
          _setStatus(status);
          _notifyExport();
        },
      );
      beautyWarnings = [...beautyWarnings, ...cutoutResult.warnings];
      // Slice E: gateways without drawtext (iOS in-process
      // FFmpeg has no libfreetype) pre-render text as overlay
      // PNGs; segment paths are planned under a per-job dir and
      // rasterised right after planning, fail-closed.
      final textBurnInMode = gateway.supportsDrawtext
          ? TextBurnInMode.drawtext
          : TextBurnInMode.prerenderedOverlay;
      String? textOverlayDir;
      if (textBurnInMode == TextBurnInMode.prerenderedOverlay) {
        final bridge = nativeBridge;
        final baseDir = bridge != null
            ? '${await bridge.appFilesDir()}/text-overlays'
            : '${Directory.systemTemp.path}/tongcut-text-overlays';
        textOverlayDir = '$baseDir/${job.id}';
        final dir = Directory(textOverlayDir);
        if (dir.existsSync()) dir.deleteSync(recursive: true);
        dir.createSync(recursive: true);
      }
      plan = entry.coverAt != null
          ? planCoverExport(
              project: cutoutResult.project,
              bin: cutoutResult.bin,
              preset: preset,
              tempOutputPath: job.tempOutputPath,
              at: entry.coverAt!,
              bundledFontPaths: bundledFontPaths,
              stickerPngPaths: stickerPngPaths,
              animatedStickerSequences: animatedStickerSequences,
              beautyPrerenderedClipIds: beautyResult.prerenderedClipIds,
              segmentationPrerenderedClipIds: cutoutResult.prerenderedClipIds,
              textBurnInMode: textBurnInMode,
              textOverlayDir: textOverlayDir,
            )
          : planExport(
              project: cutoutResult.project,
              bin: cutoutResult.bin,
              preset: preset,
              tempOutputPath: job.tempOutputPath,
              videoEncoder:
                  preset.isAudioOnly || preset.container == ExportContainer.gif
                  ? null
                  : await gateway.pickVideoEncoder(preset.videoCodec),
              bundledFontPaths: bundledFontPaths,
              stickerPngPaths: stickerPngPaths,
              animatedStickerSequences: animatedStickerSequences,
              beautyPrerenderedClipIds: beautyResult.prerenderedClipIds,
              segmentationPrerenderedClipIds: cutoutResult.prerenderedClipIds,
              textBurnInMode: textBurnInMode,
              textOverlayDir: textOverlayDir,
            );
      if (plan.textOverlaySegments.isNotEmpty) {
        await rasterizeTextOverlaySegments(plan.textOverlaySegments);
      }
    } on StateError catch (e) {
      _failQueuedExport(entry, e.message);
      return;
    } on FormatException catch (e) {
      _failQueuedExport(entry, 'Export refused: ${e.message}');
      return;
    } on ArgumentError catch (e) {
      _failQueuedExport(entry, 'Export setup failed: ${e.message}');
      return;
    } on Exception catch (e) {
      _failQueuedExport(entry, 'Export setup failed: $e');
      return;
    }
    if (job.state == ExportJobState.cancelled) {
      await _deleteQuietly(job.tempOutputPath);
      entry.finish(false);
      _notifyExport();
      return;
    }
    _warnings = [?fontWarning, ...beautyWarnings, ...plan.warnings];
    _setStatus(
      entry.coverAt != null
          ? 'Exporting cover (${preset.label}) to '
                '${job.finalOutputPath}…'
          : 'Exporting ${preset.label} to ${job.finalOutputPath}…',
    );
    _notifyExport();

    // Slice K2: release the preview decoder texture before the
    // encode starts. When the preview graph is identity it
    // holds a hardware decode session (AVPlayer/VideoToolbox
    // on iOS/macOS, MediaCodec on Android) for the clip under
    // the playhead; the export encoder needs its own hardware
    // session, and the iOS simulator in particular has no
    // guaranteed second session. (The PR #163 binary-e2e
    // timeline itself is non-identity — canvas aspect differs
    // from the sample — so no texture was alive there; this
    // removes the same class of blocker for identity-graph
    // exports.) The next preview refresh reopens the texture;
    // export correctness never depends on it. Best-effort: a
    // dispose failure must not fail the export.
    if (_previewTextureId != null) {
      _previewTextureId = null;
      _previewTexturePath = null;
      try {
        await decoderTextureSession.dispose();
      } on Object {
        // Preview session release is best-effort (above).
      }
    }

    final run = gateway.runExport(
      plan.args,
      totalDuration: entry.coverAt != null ? plan.duration : plan.duration,
      onProgress: (progress) {
        // FFmpeg progress can regress (e.g. faststart second pass);
        // the queue rightly forbids that, so clamp monotonic here.
        // A cover still reports against the timeline it seeks
        // through, so progress is real decode progress.
        if (job.state == ExportJobState.running && progress > job.progress) {
          final previousBucket = (job.progress * 20).floor();
          exportQueue.updateProgress(job.id, progress);
          // Persist progress at 5% steps so a restart shows
          // roughly where the interrupted job had reached,
          // without an IO write per progress tick.
          if ((job.progress * 20).floor() != previousBucket) {
            _persistExportQueue();
          }
          final percent = (exportOverallProgress * 100).round();
          if (percent != _lastKeeperPercent) {
            _lastKeeperPercent = percent;
            unawaited(
              exportBackgroundKeeper.update(
                exportOverallProgress,
                '${preset.label} — $percent%',
              ),
            );
          }
          _notifyExport();
        }
      },
    );
    _activeRun = run;
    if (job.state == ExportJobState.paused &&
        gateway.exportPauseMode == ExportPauseMode.checkpointRestart) {
      entry.checkpointPauseRequested = true;
      entry.interrupted = true;
      run.cancel();
    }
    // Paused during planning (before the encoder existed): apply
    // the suspension now that there is a process to suspend.
    if (job.state == ExportJobState.paused &&
        gateway.exportPauseMode != ExportPauseMode.checkpointRestart &&
        !await run.pauseAsync()) {
      _setStatus(
        'Pause is not supported for the running export on this '
        'platform; it continues. Queued exports can still be held.',
      );
      exportQueue.resume(job.id);
      _notifyExport();
    }
    try {
      final code = await run.done;
      if (entry.checkpointPauseRequested) {
        // Checkpoint pause (iOS): encoder stopped on purpose.
        // Partial deleted, job stays paused/held, completion
        // signal stays pending until resume re-encodes.
        entry.checkpointPauseRequested = false;
        await _deleteQuietly(job.tempOutputPath);
        _persistExportQueue();
        _notifyExport();
        return;
      }
      if (job.state == ExportJobState.cancelled) {
        // Cancelled while encoding: never promote the partial.
        await _deleteQuietly(job.tempOutputPath);
        entry.finish(false);
        _notifyExport();
        return;
      }
      if (code != 0) {
        _failQueuedExport(
          entry,
          'Export failed: FFmpeg exited with code $code.',
        );
        await _deleteQuietly(job.tempOutputPath);
        return;
      }
      // Fail closed: success exit but no/empty temp file is a
      // failure, never a promoted empty "export".
      final temp = File(job.tempOutputPath);
      if (!temp.existsSync() || temp.lengthSync() == 0) {
        _failQueuedExport(
          entry,
          'Export failed: encoder produced no output file.',
        );
        await _deleteQuietly(job.tempOutputPath);
        return;
      }
      if (job.state == ExportJobState.paused) {
        // Encoder finished while marked paused (pause raced the
        // final frames): resume the model so completion is legal.
        exportQueue.resume(job.id);
      }
      if (job.progress < 1) exportQueue.updateProgress(job.id, 1);
      // Promote temp -> final only now (no partial in the gallery).
      final target = File(job.finalOutputPath);
      target.parent.createSync(recursive: true);
      if (target.existsSync()) target.deleteSync();
      temp.renameSync(job.finalOutputPath);
      exportQueue.complete(job.id);
      _lastExportedFilePath = job.finalOutputPath;
      exportQueue.acknowledgeFileAction(job.id);
      _setStatus(
        entry.coverAt != null
            ? 'Cover exported: ${job.finalOutputPath}'
            : 'Export complete: ${job.finalOutputPath}',
      );
      // Mobile: also publish the finished file to the gallery
      // (Android Movies/TongCut, iOS Photos; covers as photos).
      // Only now, after success — a partial file never reaches
      // the gallery. A publish failure does not undo the export;
      // the status line says so plainly.
      final bridge = nativeBridge;
      if (bridge != null) {
        try {
          final displayName = job.finalOutputPath.split('/').last;
          final uri = preset.isImage
              ? await bridge.publishPhoto(job.finalOutputPath, displayName)
              : await bridge.publishExport(job.finalOutputPath, displayName);
          _setStatus('Export complete: saved to gallery ($uri)');
        } on Exception catch (e) {
          _setStatus(
            'Export complete: ${job.finalOutputPath} '
            '(gallery publish failed: $e)',
          );
        }
      }
      entry.finish(true);
      _persistExportQueue();
      _notifyExport();
    } on MediaGatewayException catch (e) {
      if (entry.checkpointPauseRequested) {
        entry.checkpointPauseRequested = false;
        await _deleteQuietly(job.tempOutputPath);
        _persistExportQueue();
        _notifyExport();
        return;
      }
      if (job.state == ExportJobState.cancelled) {
        await _deleteQuietly(job.tempOutputPath);
        entry.finish(false);
        _notifyExport();
        return;
      }
      _failQueuedExport(entry, 'Export failed: ${e.message}');
      await _deleteQuietly(job.tempOutputPath);
    }
  }

  void _failQueuedExport(_QueuedExport entry, String message) {
    final job = entry.job;
    if (job.state == ExportJobState.running ||
        job.state == ExportJobState.paused) {
      exportQueue.fail(job.id, message);
      exportQueue.acknowledgeFileAction(job.id);
    }
    _setStatus(message);
    entry.finish(false);
    _persistExportQueue();
    _notifyExport();
  }

  static String _pathWithContainerExtension(
    String path,
    ExportContainer container,
  ) {
    final ext = '.${container.extension}';
    if (path.toLowerCase().endsWith(ext)) return path;
    final slash = path.lastIndexOf('/');
    final dot = path.lastIndexOf('.');
    if (dot > slash && dot > 0) return '${path.substring(0, dot)}$ext';
    return '$path$ext';
  }

  /// Pauses one job: a queued job is held before it starts
  /// (every platform); the running job pauses by the
  /// platform mechanism ([ExportPauseMode]): encoder really
  /// suspended (POSIX/Android SIGSTOP, Windows thread
  /// suspension — resume continues), or checkpoint stop on
  /// iOS (resume re-encodes from the start, labelled).
  /// Returns true when paused/held.
  Future<bool> pauseExportJob(String jobId) async {
    final job = exportQueue.jobs.where((j) => j.id == jobId).firstOrNull;
    if (job == null) return false;
    if (job.state == ExportJobState.queued) {
      exportQueue.pause(jobId);
      _setStatus(
        'Export held: ${job.preset.label} will not start until resumed.',
      );
      _persistExportQueue();
      _notifyExport();
      return true;
    }
    if (job.state != ExportJobState.running) return false;
    if (!gateway.exportPauseSupported) {
      _setStatus(
        'Pause is not supported for the running export on this '
        'platform (the encoder cannot be suspended safely); it '
        'continues. Queued exports can still be held, and this '
        'one can be cancelled.',
      );
      _notifyExport();
      return false;
    }
    final entry = _queuedExports[jobId];
    if (gateway.exportPauseMode == ExportPauseMode.checkpointRestart) {
      if (entry == null) return false;
      entry.checkpointPauseRequested = true;
      entry.interrupted = true;
      exportQueue.pause(jobId);
      _activeRun?.cancel();
      _setStatus(
        'Export paused at ${(job.progress * 100).round()}%: '
        '${job.preset.label}. Resume re-encodes from the start '
        '(the iOS encoder runs in-process and cannot be '
        'suspended in place).',
      );
      _persistExportQueue();
      _notifyExport();
      return true;
    }
    final run = _activeRun;
    if (run != null && !await run.pauseAsync()) {
      _setStatus('Export pause was refused by the encoder process.');
      _notifyExport();
      return false;
    }
    exportQueue.pause(jobId);
    _setStatus(
      'Export paused at ${(job.progress * 100).round()}%: '
      '${job.preset.label}. Resume continues the same encode.',
    );
    _persistExportQueue();
    _notifyExport();
    return true;
  }

  /// Resumes a paused/held job. A held queued job re-enters
  /// the queue; a suspended running job's encoder is
  /// continued; a checkpoint/interrupted job re-queues and
  /// re-encodes from the start.
  Future<bool> resumeExportJob(String jobId) async {
    final job = exportQueue.jobs.where((j) => j.id == jobId).firstOrNull;
    if (job == null || job.state != ExportJobState.paused) return false;
    final entry = _queuedExports[jobId];
    if (entry != null && entry.interrupted) {
      entry.interrupted = false;
      exportQueue.requeuePaused(jobId, reason: 'checkpoint-resume');
      exportQueue.acknowledgeFileAction(jobId);
      _setStatus(
        'Export resumed: ${job.preset.label} re-encodes from '
        'the start.',
      );
      unawaited(exportBackgroundKeeper.start('Exporting video'));
      _persistExportQueue();
      unawaited(_pumpExportQueue());
      _notifyExport();
      return true;
    }
    if (_activeExport?.job.id == jobId) {
      final run = _activeRun;
      if (run != null && !await run.resumeAsync()) {
        _setStatus('Export resume was refused by the encoder process.');
        _notifyExport();
        return false;
      }
      exportQueue.resume(jobId);
      _setStatus('Export resumed: ${job.preset.label}.');
    } else {
      exportQueue.resume(jobId);
      _setStatus('Export released: ${job.preset.label} is queued again.');
      unawaited(exportBackgroundKeeper.start('Exporting video'));
      unawaited(_pumpExportQueue());
    }
    _persistExportQueue();
    _notifyExport();
    return true;
  }

  /// Cancels one job (queued, held, running or paused). The
  /// partial file is deleted and never promoted/published.
  bool cancelExportJob(String jobId) {
    final job = exportQueue.jobs.where((j) => j.id == jobId).firstOrNull;
    if (job == null) return false;
    if (job.state != ExportJobState.queued &&
        job.state != ExportJobState.running &&
        job.state != ExportJobState.paused) {
      return false;
    }
    final isActive = _activeExport?.job.id == jobId;
    exportQueue.cancel(jobId);
    exportQueue.acknowledgeFileAction(jobId);
    if (isActive) {
      // Kills the encoder (continuing it first if suspended);
      // _runQueuedExport sees the cancelled state and cleans up.
      _activeRun?.cancel();
    } else {
      _queuedExports[jobId]?.finish(false);
      unawaited(_deleteQuietly(job.tempOutputPath));
    }
    _setStatus('Export cancelled: ${job.preset.label}; partial file deleted.');
    _persistExportQueue();
    _notifyExport();
    return true;
  }

  /// Retries a failed job (same snapshot + output path) while
  /// attempts remain.
  bool retryExportJob(String jobId) {
    final job = exportQueue.jobs.where((j) => j.id == jobId).firstOrNull;
    final entry = _queuedExports[jobId];
    if (job == null || entry == null || !job.canRetry) return false;
    exportQueue.retry(jobId);
    entry.resetDone();
    _setStatus('Export re-queued: ${job.preset.label}.');
    unawaited(exportBackgroundKeeper.start('Exporting video'));
    _persistExportQueue();
    unawaited(_pumpExportQueue());
    _notifyExport();
    return true;
  }

  /// Cancels every queued/held/running/paused job.
  void cancelAllExports() {
    for (final job in List.of(exportQueue.jobs)) {
      cancelExportJob(job.id);
    }
  }

  /// Removes finished (completed/cancelled/exhausted) jobs from
  /// the panel. Returns how many were cleared.
  int clearFinishedExports() {
    final terminalIds = exportQueue.jobs
        .where((j) => j.isTerminal)
        .map((j) => j.id)
        .toSet();
    final removed = exportQueue.pruneTerminal();
    _queuedExports.removeWhere((id, _) => terminalIds.contains(id));
    if (_activeJob != null && terminalIds.contains(_activeJob!.id)) {
      _activeJob = exportQueue.jobs.lastOrNull;
    }
    _persistExportQueue();
    _notifyExport();
    return removed;
  }

  /// Back-compat: cancel the currently running/paused export.
  void cancelExport() {
    final job = _activeExport?.job ?? _activeJob;
    if (job == null) return;
    cancelExportJob(job.id);
  }

  Future<void> _deleteQuietly(String path) async {
    try {
      final file = File(path);
      if (file.existsSync()) file.deleteSync();
    } catch (_) {
      // Best effort: the status line already told the truth.
    }
  }

  void _setStatus(String status) => _status = status;

  /// Export-queue notify that is safe after dispose (a queue
  /// settling while the editor closes must not throw).
  void _notifyExport() {
    if (!_disposed) notifyListeners();
  }

  static String _formatDuration(Duration? d) {
    if (d == null) return 'still image';
    final seconds = d.inMicroseconds / 1e6;
    return '${seconds.toStringAsFixed(1)}s';
  }

  @override
  void dispose() {
    _disposed = true;
    // Leaving the editor / closing the app must not lose the
    // queue (slice B): a running job is checkpoint-held in
    // the persisted manifest (resume re-encodes), queued and
    // held jobs persist as they are. The encoder itself is
    // stopped — it cannot outlive the controller honestly.
    final active = _activeExport;
    if (active != null &&
        (active.job.state == ExportJobState.running ||
            active.job.state == ExportJobState.paused)) {
      active.interrupted = true;
      active.checkpointPauseRequested = true;
      if (active.job.state == ExportJobState.running) {
        exportQueue.pause(active.job.id);
      }
      _persistExportQueue();
    }
    _activeRun?.cancel();
    unawaited(exportBackgroundKeeper.stop());
    _proxyManager?.dispose();
    _playing = false;
    _previewAudioGeneration++;
    _playTimer?.cancel();
    _previewAudioRestartTimer?.cancel();
    _previewAudioRender?.cancel();
    unawaited(previewAudioPlayer.stop());
    if (_recordingVoiceover) unawaited(voiceRecorder.cancel());
    final file = _previewAudioFile;
    if (file != null) {
      unawaited(File(file).delete().catchError((_) => File(file)));
    }
    super.dispose();
  }
}

/// M1 preview-audio lifecycle, surfaced honestly in the editor.
enum PreviewAudioState { idle, rendering, playing, silent, unavailable }

extension<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}

/// One export to enqueue via [EditorController.enqueueExports]:
/// a single export, one batch item, or (with [coverAt]) a
/// cover/thumbnail still at that timeline instant.
class ExportQueueRequest {
  const ExportQueueRequest({
    required this.preset,
    required this.finalOutputPath,
    this.coverAt,
  });

  final ExportPreset preset;
  final String finalOutputPath;

  /// Non-null = cover still at this instant; [preset] must be a
  /// PNG/JPEG cover preset.
  final Duration? coverAt;
}

/// Result of enqueueing a batch: the jobs queued plus a refusal
/// reason per item that was NOT queued (capability, duplicate
/// path, cover misuse) — nothing is silently dropped.
class ExportEnqueueResult {
  const ExportEnqueueResult({required this.jobs, required this.refusals});

  final List<ExportJob> jobs;
  final List<String> refusals;
}

/// A queued job plus the project/bin snapshot it encodes and its
/// completion signal (for callers that await one job).
class _QueuedExport {
  _QueuedExport({
    required this.job,
    required this.project,
    required this.bin,
    required this.coverAt,
    this.interrupted = false,
  });

  final ExportJob job;
  final core.Project project;
  final Map<String, media.ProbedMediaAsset> bin;
  final Duration? coverAt;

  /// Resume re-encodes from the start (checkpoint pause or
  /// app-restart interruption). Persisted with the job.
  bool interrupted;

  /// Checkpoint pause requested while encoding: the run is
  /// being stopped on purpose; its exit must hold the job,
  /// not fail it.
  bool checkpointPauseRequested = false;
  Completer<bool> done = Completer<bool>();

  void finish(bool ok) {
    if (!done.isCompleted) done.complete(ok);
  }

  void resetDone() {
    if (done.isCompleted) done = Completer<bool>();
  }
}
