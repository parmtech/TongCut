import Flutter
import Photos
import XCTest

@testable import Runner

/// K1 simulator proof for the bundled iOS FFmpeg + Photos save.
///
/// These tests run against the real embedded frameworks
/// (TongCutFFmpeg.framework + LGPL libav* frameworks) in the
/// ios-ffmpeg CI workflow: VideoToolbox encode, ffprobe, frame
/// extract, export transcode with progress, and a Photos save.
/// That is simulator evidence only — a real iPhone run is NOT RUN
/// (docs/DEVICE_MATRIX.md). The PHPicker/Files picker UI itself is
/// not automated; its copy-into-imports naming logic is unit
/// tested here and the channel contract is pinned in Dart tests.
///
/// A UI-only build (frameworks not staged) skips instead of
/// failing, unless TONGCUT_REQUIRE_BUNDLED_FFMPEG=1 is set in the
/// test environment (CI sets it, so a missing embed fails closed).
final class IosFFmpegTests: XCTestCase {
  private var requireBundled: Bool {
    ProcessInfo.processInfo.environment["TONGCUT_REQUIRE_BUNDLED_FFMPEG"]
      == "1"
  }

  private func requireFramework() throws {
    if TongCutFFmpegRunner.shared.isBundled { return }
    if requireBundled {
      XCTFail(
        "TongCutFFmpeg.framework is not embedded but "
          + "TONGCUT_REQUIRE_BUNDLED_FFMPEG=1"
      )
    }
    throw XCTSkip("Bundled FFmpeg not staged in this build (UI-only)")
  }

  private func runFfmpeg(
    _ args: [String], ffprobe: Bool = false
  ) throws -> TongCutFFmpegRunner.Result {
    let expectation = expectation(description: "ffmpeg run")
    var outcome: Result<TongCutFFmpegRunner.Result, Error>?
    // -nostdin is an FFmpeg-only option; ffprobe rejects it
    // ("Option not found") and never reads stdin.
    TongCutFFmpegRunner.shared.run(
      id: "xctest-\(UUID().uuidString)",
      args: ffprobe ? args : ["-nostdin"] + args,
      ffprobe: ffprobe, onProgressUs: nil
    ) { result in
      outcome = result
      expectation.fulfill()
    }
    wait(for: [expectation], timeout: 120)
    return try XCTUnwrap(outcome).get()
  }

  func testBundledFrameworkEmbedded() throws {
    try requireFramework()
    XCTAssertTrue(TongCutFFmpegRunner.shared.isBundled)
    // Licence notices ship inside the app bundle.
    let licence = Bundle.main.bundlePath + "/ffmpeg-licence/LICENCE_NOTICES.md"
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: licence),
      "ffmpeg-licence/LICENCE_NOTICES.md missing from app bundle"
    )
  }

  func testEncodersContainVideoToolboxAndNoGpl() throws {
    try requireFramework()
    let result = try runFfmpeg(["-hide_banner", "-encoders"])
    XCTAssertEqual(result.exitCode, 0, result.stderr)
    let text = String(data: result.stdout, encoding: .utf8) ?? ""
    XCTAssertTrue(text.contains("h264_videotoolbox"), text)
    XCTAssertTrue(text.contains("hevc_videotoolbox"), text)
    XCTAssertFalse(text.contains("libx264"), "GPL encoder in LGPL build")
    XCTAssertFalse(text.contains("libx265"), "GPL encoder in LGPL build")
  }

  private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("tongcut-k1-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true
    )
    return dir
  }

  /// Generates a synthetic clip with VideoToolbox H.264 + AAC,
  /// exactly like the Dart gateway's sample clip.
  private func generateSample(in dir: URL) throws -> String {
    let sample = dir.appendingPathComponent("sample.mp4").path
    let result = try runFfmpeg([
      "-y", "-v", "error",
      "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30:duration=2",
      "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=2",
      "-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p",
      "-c:a", "aac", "-shortest", sample,
    ])
    XCTAssertEqual(result.exitCode, 0, result.stderr)
    XCTAssertTrue(FileManager.default.fileExists(atPath: sample))
    return sample
  }

  func testGenerateSampleWithVideoToolbox() throws {
    try requireFramework()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    _ = try generateSample(in: dir)
  }

  func testProbeAndFrameExtract() throws {
    try requireFramework()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let sample = try generateSample(in: dir)
    // Probe it back with the in-process ffprobe.
    var result = try runFfmpeg(
      [
        "-v", "error", "-show_format", "-show_streams", "-of", "json",
        sample,
      ], ffprobe: true
    )
    XCTAssertEqual(result.exitCode, 0, result.stderr)
    let json = String(data: result.stdout, encoding: .utf8) ?? ""
    XCTAssertTrue(
      json.contains("\"codec_name\": \"h264\""),
      "json=\(json) stderr=\(result.stderr)"
    )
    XCTAssertTrue(
      json.contains("\"codec_name\": \"aac\""),
      "json=\(json) stderr=\(result.stderr)"
    )

    // Extract one preview frame as PNG bytes on stdout.
    result = try runFfmpeg([
      "-v", "error", "-ss", "0.500", "-i", sample,
      "-frames:v", "1", "-vf", "scale=160:-2",
      "-f", "image2", "-vcodec", "png", "-",
    ])
    XCTAssertEqual(result.exitCode, 0, result.stderr)
    XCTAssertEqual(
      Array(result.stdout.prefix(4)), [0x89, 0x50, 0x4E, 0x47],
      "frame extract did not return PNG bytes: "
        + "stdout=\(result.stdout.count) bytes stderr=\(result.stderr)"
    )

  }

  func testExportProgressAndReuse() throws {
    try requireFramework()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let sample = try generateSample(in: dir)
    // Export transcode with progress, like a timeline export.
    let exported = dir.appendingPathComponent("export.mp4").path
    // No XCTest expectation for progress: an expectation that is
    // fulfilled but never waited on fails the test ("unwaited
    // expectation"). sawProgress + the export-done wait below
    // prove progress arrived before completion.
    var sawProgress = false
    let exportDone = expectation(description: "export done")
    var exportOutcome: Result<TongCutFFmpegRunner.Result, Error>?
    TongCutFFmpegRunner.shared.run(
      id: "xctest-export",
      args: [
        "-nostdin", "-hide_banner", "-nostats", "-progress", "pipe:1",
        "-y", "-i", sample,
        "-vf", "scale=256:192,format=yuv420p",
        "-c:v", "h264_videotoolbox", "-b:v", "800k",
        "-c:a", "aac", "-movflags", "+faststart", exported,
      ],
      ffprobe: false,
      onProgressUs: { _ in sawProgress = true }
    ) { outcome in
      exportOutcome = outcome
      exportDone.fulfill()
    }
    wait(for: [exportDone], timeout: 120)
    let exportResult = try XCTUnwrap(exportOutcome).get()
    XCTAssertEqual(exportResult.exitCode, 0, exportResult.stderr)
    XCTAssertTrue(
      sawProgress,
      "no -progress updates during export: "
        + "stdout=\(exportResult.stdout.count) bytes "
        + "stderr=\(exportResult.stderr)"
    )
    let size = try FileManager.default
      .attributesOfItem(atPath: exported)[.size] as? Int ?? 0
    XCTAssertGreaterThan(
      size, 1024, "export too small; stderr=\(exportResult.stderr)"
    )

    // A second run after the export proves in-process reuse (the
    // front-end global state resets between runs).
    let reuse = try runFfmpeg(["-hide_banner", "-encoders"])
    XCTAssertEqual(reuse.exitCode, 0, reuse.stderr)
  }

  /// Slice E: the bundled iOS build has NO drawtext/subtitles
  /// filter (no libfreetype/libass deps) — pin that fact so the
  /// Dart planner's pre-rendered text overlay mode stays the
  /// only text path on iOS, and a future deps change is a
  /// deliberate, visible decision.
  func testNoDrawtextFilterInBundledBuild() throws {
    try requireFramework()
    let result = try runFfmpeg(["-hide_banner", "-filters"])
    XCTAssertEqual(result.exitCode, 0, result.stderr)
    let text = String(data: result.stdout, encoding: .utf8) ?? ""
    XCTAssertFalse(
      text.contains(" drawtext "),
      "drawtext appeared in the iOS build; revisit slice E text mode"
    )
    XCTAssertTrue(text.contains(" overlay "), text)
    XCTAssertTrue(text.contains(" tpad "), text)
  }

  /// Slice E complex-timeline graph: base + late overlay
  /// (tpad-ed secondary) + looped transparent PNG text overlay
  /// (the pre-rendered text shape) + audio mix, thread-capped,
  /// must complete in-process with progress — the hang shape.
  /// Simulator evidence only; real iPhone NOT RUN.
  func testComplexTimelineGraphCompletes() throws {
    try requireFramework()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let sample = try generateSample(in: dir)
    // Transparent PNG standing in for a pre-rendered text segment.
    let png = dir.appendingPathComponent("text-0.png").path
    var result = try runFfmpeg([
      "-y", "-v", "error",
      "-f", "lavfi", "-i", "color=c=white@0.9:size=160x40:rate=1",
      "-frames:v", "1", png,
    ])
    XCTAssertEqual(result.exitCode, 0, result.stderr)
    let exported = dir.appendingPathComponent("complex.mp4").path
    var sawProgress = false
    let done = expectation(description: "complex export done")
    var outcome: Result<TongCutFFmpegRunner.Result, Error>?
    // Sample is 2s; overlay + text are late (1.2s-2s) secondaries.
    let graph =
      "[1:v]trim=0:0.8,setpts=PTS-STARTPTS+1.2/TB,scale=160:120,"
      // setpts to zero before tpad: tpad re-bases at first PTS.
      + "format=rgba,setpts=PTS-1.2/TB,"
      + "tpad=start_mode=add:start_duration=1.2:color=black@0,"
      + "tpad=stop_mode=add:stop_duration=0.0:color=black@0,fps=30[ov];"
      + "[0:v][ov]overlay=x=10:y=10:enable='between(t,1.2,2)'"
      + ":eof_action=pass[vc0];"
      + "[2:v]format=rgba,fps=30[txt0];"
      + "[vc0][txt0]overlay=x='16':y='16'"
      + ":enable='between(t,0.2,1.8)':eof_action=pass[vfinal];"
      + "[0:a]aresample=48000[afinal]"
    TongCutFFmpegRunner.shared.run(
      id: "xctest-complex",
      args: [
        "-nostdin", "-hide_banner", "-nostats", "-progress", "pipe:1",
        "-filter_threads", "2", "-filter_complex_threads", "2",
        "-y",
        "-threads", "2", "-i", sample,
        "-threads", "2", "-i", sample,
        "-loop", "1", "-t", "2", "-framerate", "30", "-i", png,
        "-filter_complex", graph,
        "-map", "[vfinal]", "-map", "[afinal]",
        "-t", "2",
        "-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-movflags", "+faststart", exported,
      ],
      ffprobe: false,
      onProgressUs: { _ in sawProgress = true }
    ) { result in
      outcome = result
      done.fulfill()
    }
    wait(for: [done], timeout: 90)
    result = try XCTUnwrap(outcome).get()
    XCTAssertEqual(result.exitCode, 0, result.stderr)
    XCTAssertTrue(sawProgress, "no progress during complex export")
    let size = try FileManager.default
      .attributesOfItem(atPath: exported)[.size] as? Int ?? 0
    XCTAssertGreaterThan(size, 1024, "complex export too small")
    // Encoder still reusable after the complex graph.
    let reuse = try runFfmpeg(["-hide_banner", "-encoders"])
    XCTAssertEqual(reuse.exitCode, 0, reuse.stderr)
  }

  /// Slice K (9.7): the exact PR #152 hang sequence in one
  /// process — sample generate, ffprobe, complex-graph export,
  /// then the SAME complex export again. The second run proves
  /// the in-process front-end resets after a complex graph (not
  /// just after a simple transcode); each wait is bounded so a
  /// hang fails this test instead of the whole CI job.
  /// Simulator evidence only; real iPhone NOT RUN.
  func testComplexGraphRepeatAfterProbe() throws {
    try requireFramework()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let sample = try generateSample(in: dir)
    let probe = try runFfmpeg(
      [
        "-v", "error", "-show_format", "-show_streams", "-of", "json",
        sample,
      ], ffprobe: true
    )
    XCTAssertEqual(probe.exitCode, 0, probe.stderr)
    let png = dir.appendingPathComponent("text-0.png").path
    var result = try runFfmpeg([
      "-y", "-v", "error",
      "-f", "lavfi", "-i", "color=c=white@0.9:size=160x40:rate=1",
      "-frames:v", "1", png,
    ])
    XCTAssertEqual(result.exitCode, 0, result.stderr)
    let graph =
      "[1:v]trim=0:0.8,setpts=PTS-STARTPTS+1.2/TB,scale=160:120,"
      + "format=rgba,setpts=PTS-1.2/TB,"
      + "tpad=start_mode=add:start_duration=1.2:color=black@0,"
      + "tpad=stop_mode=add:stop_duration=0.0:color=black@0,fps=30[ov];"
      + "[0:v][ov]overlay=x=10:y=10:enable='between(t,1.2,2)'"
      + ":eof_action=pass[vc0];"
      + "[2:v]format=rgba,fps=30[txt0];"
      + "[vc0][txt0]overlay=x='16':y='16'"
      + ":enable='between(t,0.2,1.8)':eof_action=pass[vfinal];"
      + "[0:a]aresample=48000[afinal]"
    for run in 1...2 {
      let exported = dir.appendingPathComponent("complex-\(run).mp4").path
      result = try runFfmpeg([
        "-hide_banner", "-nostats",
        "-filter_threads", "2", "-filter_complex_threads", "2",
        "-y",
        "-threads", "2", "-i", sample,
        "-threads", "2", "-i", sample,
        "-loop", "1", "-t", "2", "-framerate", "30", "-i", png,
        "-filter_complex", graph,
        "-map", "[vfinal]", "-map", "[afinal]",
        "-t", "2",
        "-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p",
        "-c:a", "aac", "-movflags", "+faststart", exported,
      ])
      XCTAssertEqual(
        result.exitCode, 0, "complex run \(run): \(result.stderr)"
      )
      let size = try FileManager.default
        .attributesOfItem(atPath: exported)[.size] as? Int ?? 0
      XCTAssertGreaterThan(size, 1024, "complex run \(run) too small")
    }
  }

  /// Slice K2: planner-shaped 720p complex graph in-process.
  /// The app-binary simulator gate (PR #163) hung at
  /// overall=0.0 on exactly this shape — concat of two base
  /// segments scaled/padded to 1280x720, three pre-rendered
  /// text-overlay PNG secondaries, one tpad-ed shape-sticker
  /// secondary, VideoToolbox encode with the export preset's
  /// bitrate/maxrate/bufsize/-r/+faststart tail and
  /// `-allow_sw 1` (simulator has no guaranteed hardware
  /// encoder session) — while the smaller hand-written
  /// complex graph above completed. This test pins the full
  /// shape below the app binary: if it passes and the binary
  /// gate still hangs, the fault is in the Dart/channel/queue
  /// layer, not the graph or encoder. Progress must ADVANCE
  /// (max out_time > 0), not merely arrive. Simulator
  /// evidence only; real iPhone NOT RUN.
  func testPlannerShaped720pComplexGraphCompletes() throws {
    try requireFramework()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    // 6s sample like the binary e2e's addSampleClip.
    let sample = dir.appendingPathComponent("sample.mp4").path
    var result = try runFfmpeg([
      "-y", "-v", "error",
      "-f", "lavfi", "-i", "testsrc2=size=320x240:rate=30:duration=6",
      "-f", "lavfi", "-i", "sine=frequency=440:sample_rate=48000:duration=6",
      "-c:v", "h264_videotoolbox", "-allow_sw", "1",
      "-pix_fmt", "yuv420p", "-c:a", "aac", "-shortest", sample,
    ])
    XCTAssertEqual(result.exitCode, 0, result.stderr)
    // Transparent PNGs standing in for text/caption/word/shape.
    var pngs: [String] = []
    for name in ["text", "caption", "shape", "word"] {
      let png = dir.appendingPathComponent("\(name).png").path
      result = try runFfmpeg([
        "-y", "-v", "error",
        "-f", "lavfi", "-i", "color=c=white@0.9:size=300x60:rate=1",
        "-frames:v", "1", png,
      ])
      XCTAssertEqual(result.exitCode, 0, result.stderr)
      pngs.append(png)
    }
    let exported = dir.appendingPathComponent("planner720.mp4").path
    // Planner graph shape (export_planner.dart): base concat
    // (0-2s + 2-5s of the same file), text 0.2-1.8, caption
    // 3.4-4.8, shape sticker 2.8-3.8 (tpad-ed secondary),
    // word sticker 3.9-4.9; 5s timeline at 1280x720.
    let graph =
      "[0:v]trim=start=0:end=2,setpts=PTS-STARTPTS,"
      + "scale=960:720:flags=lanczos,"
      + "pad=1280:720:(ow-iw)/2:(oh-ih)/2:color=0x000000,"
      + "setsar=1,format=yuv420p,fps=30[v0];"
      + "[0:a]atrim=start=0:end=2,asetpts=PTS-STARTPTS,"
      + "aresample=48000,aformat=channel_layouts=stereo[a0];"
      + "[1:v]trim=start=2:end=5,setpts=PTS-STARTPTS,"
      + "scale=960:720:flags=lanczos,"
      + "pad=1280:720:(ow-iw)/2:(oh-ih)/2:color=0x000000,"
      + "setsar=1,format=yuv420p,fps=30[v1];"
      + "[1:a]atrim=start=2:end=5,asetpts=PTS-STARTPTS,"
      + "aresample=48000,aformat=channel_layouts=stereo[a1];"
      + "[v0][a0][v1][a1]concat=n=2:v=1:a=1[vbase][abase];"
      + "[2:v]format=rgba,fps=30[txt0];"
      + "[vbase][txt0]overlay=x='60':y='53'"
      + ":enable='between(t,0.2,1.8)':eof_action=pass[vc0];"
      + "[3:v]format=rgba,fps=30[txt1];"
      + "[vc0][txt1]overlay=x='(main_w-overlay_w)/2-4'"
      + ":y='main_h-overlay_h-40'"
      + ":enable='between(t,3.4,4.8)':eof_action=pass[vc1];"
      + "[4:v]scale=194:194,format=rgba,"
      + "setpts=PTS-STARTPTS+2.8/TB,setpts=PTS-2.8/TB,"
      + "tpad=start_mode=add:start_duration=2.8:color=black@0,"
      + "tpad=stop_mode=add:stop_duration=1.2:color=black@0,"
      + "fps=30[shape1];"
      + "[vc1][shape1]overlay=x=448:y=216"
      + ":enable='between(t,2.8,3.8)':eof_action=pass[vc2];"
      + "[5:v]format=rgba,fps=30[txt2];"
      + "[vc2][txt2]overlay=x='444':y='248'"
      + ":enable='between(t,3.9,4.9)':eof_action=pass[vc3];"
      + "[vc3]fps=30[vfinal];[abase]anull[afinal]"
    var maxOutTimeUs: Int64 = 0
    var progressCallbacks = 0
    let done = expectation(description: "planner 720p export done")
    var outcome: Result<TongCutFFmpegRunner.Result, Error>?
    TongCutFFmpegRunner.shared.run(
      id: "xctest-planner720",
      args: [
        "-nostdin", "-filter_threads", "2",
        "-filter_complex_threads", "2",
        "-hide_banner", "-nostats", "-progress", "pipe:1",
        "-y",
        "-threads", "2", "-i", sample,
        "-threads", "2", "-i", sample,
        "-threads", "2", "-loop", "1", "-t", "5",
        "-framerate", "30", "-i", pngs[0],
        "-threads", "2", "-loop", "1", "-t", "5",
        "-framerate", "30", "-i", pngs[1],
        "-threads", "2", "-loop", "1", "-t", "1",
        "-framerate", "30", "-i", pngs[2],
        "-threads", "2", "-loop", "1", "-t", "5",
        "-framerate", "30", "-i", pngs[3],
        "-filter_complex", graph,
        "-map", "[vfinal]", "-map", "[afinal]", "-t", "5",
        "-c:v", "h264_videotoolbox", "-allow_sw", "1",
        "-b:v", "5000k", "-maxrate", "7500k", "-bufsize", "15000k",
        "-pix_fmt", "yuv420p", "-r", "30",
        "-c:a", "aac", "-b:a", "192k", "-ar", "48000", "-ac", "2",
        "-movflags", "+faststart", "-f", "mp4", exported,
      ],
      ffprobe: false,
      onProgressUs: { outTimeUs in
        progressCallbacks += 1
        if outTimeUs > maxOutTimeUs { maxOutTimeUs = outTimeUs }
      }
    ) { result in
      outcome = result
      done.fulfill()
    }
    wait(for: [done], timeout: 180)
    result = try XCTUnwrap(outcome).get()
    XCTAssertEqual(result.exitCode, 0, result.stderr)
    XCTAssertGreaterThan(
      maxOutTimeUs, 0,
      "progress never advanced (callbacks=\(progressCallbacks)); "
        + "stderr=\(result.stderr)")
    let size = try FileManager.default
      .attributesOfItem(atPath: exported)[.size] as? Int ?? 0
    XCTAssertGreaterThan(size, 10000, "planner 720p export too small")
    // Encoder still reusable after the planner-shaped graph.
    let reuse = try runFfmpeg(["-hide_banner", "-encoders"])
    XCTAssertEqual(reuse.exitCode, 0, reuse.stderr)
  }

  /// Slice E: cancelling twice must not kill the app (second
  /// SIGINT would exit() in-process) and the next run must work.
  func testDoubleCancelDoesNotKillApp() throws {
    try requireFramework()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let out = dir.appendingPathComponent("long.mp4").path
    let done = expectation(description: "cancelled export done")
    var outcome: Result<TongCutFFmpegRunner.Result, Error>?
    TongCutFFmpegRunner.shared.run(
      id: "xctest-double-cancel",
      args: [
        "-nostdin", "-y", "-v", "error",
        "-f", "lavfi", "-i", "testsrc2=size=1280x720:rate=30:duration=120",
        "-c:v", "h264_videotoolbox", "-pix_fmt", "yuv420p", out,
      ],
      ffprobe: false, onProgressUs: nil
    ) { result in
      outcome = result
      done.fulfill()
    }
    // Let it get going, then cancel twice (watchdog + user race).
    Thread.sleep(forTimeInterval: 1.0)
    TongCutFFmpegRunner.shared.cancel(id: "xctest-double-cancel")
    TongCutFFmpegRunner.shared.cancel(id: "xctest-double-cancel")
    wait(for: [done], timeout: 60)
    let result = try XCTUnwrap(outcome).get()
    XCTAssertNotEqual(result.exitCode, 0, "cancelled encode reported success")
    let reuse = try runFfmpeg(["-hide_banner", "-encoders"])
    XCTAssertEqual(reuse.exitCode, 0, reuse.stderr)
  }

  func testPhotosSave() throws {
    try requireFramework()
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    let exported = try generateSample(in: dir)
    // Save the export to Photos through the bridge's own code
    // path. CI pre-grants photos-add on the simulator
    // (simctl privacy grant); without authorization this fails
    // honestly rather than pretending.
    let bridge = IosMediaBridge(messenger: DummyMessenger())
    let saveExpectation = expectation(description: "photos save")
    var saveOutcome: Result<String, Error>?
    bridge.saveExportToPhotos(path: exported) { outcome in
      saveOutcome = outcome
      saveExpectation.fulfill()
    }
    wait(for: [saveExpectation], timeout: 60)
    let identifier = try XCTUnwrap(saveOutcome).get()
    XCTAssertFalse(identifier.isEmpty)
  }

  /// M2: drafts live in Application Support, never Documents,
  /// Caches or tmp; the directory is created by the bridge.
  func testDraftsDirIsApplicationSupport() throws {
    let bridge = IosMediaBridge(messenger: DummyMessenger())
    let support = bridge.appSupportDir()
    let drafts = bridge.draftsDir()
    XCTAssertTrue(
      support.path.contains("Application Support"), support.path
    )
    XCTAssertEqual(drafts.deletingLastPathComponent().path, support.path)
    XCTAssertEqual(drafts.lastPathComponent, "drafts")
    XCTAssertFalse(drafts.path.contains("Documents"), drafts.path)
    XCTAssertFalse(drafts.path.contains("Caches"), drafts.path)
    XCTAssertFalse(drafts.path.hasPrefix("/tmp"), drafts.path)
    var isDirectory: ObjCBool = false
    XCTAssertTrue(
      FileManager.default.fileExists(
        atPath: drafts.path, isDirectory: &isDirectory
      ) && isDirectory.boolValue
    )
    // A draft written there reads back (persistence smoke), then
    // is removed so the simulator stays clean.
    let draft = drafts.appendingPathComponent("m2-xctest-draft.tongcut")
    try Data("{\"kind\":\"m2-xctest\"}".utf8).write(to: draft)
    defer { try? FileManager.default.removeItem(at: draft) }
    XCTAssertEqual(
      try String(contentsOf: draft, encoding: .utf8),
      "{\"kind\":\"m2-xctest\"}"
    )
  }

  func testIsImagePath() {
    XCTAssertTrue(IosMediaBridge.isImagePath("/exports/photo.png"))
    XCTAssertTrue(IosMediaBridge.isImagePath("/exports/IMG_1.JPG"))
    XCTAssertTrue(IosMediaBridge.isImagePath("photo.heic"))
    XCTAssertFalse(IosMediaBridge.isImagePath("/exports/clip.mp4"))
    XCTAssertFalse(IosMediaBridge.isImagePath("/exports/photo"))
    XCTAssertFalse(IosMediaBridge.isImagePath("/exports/photo.bin"))
  }

  /// M2: a finished PNG saves to Photos as an image asset through
  /// the bridge's own code path (simulator; CI pre-grants
  /// photos-add). Real iPhone is NOT RUN.
  func testSavePhotoToPhotos() throws {
    let dir = try makeTempDir()
    defer { try? FileManager.default.removeItem(at: dir) }
    // 1x1 transparent PNG.
    let png = try XCTUnwrap(
      Data(
        base64Encoded:
          "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8"
          + "Xw8AAwMCAO+ip1sAAAAASUVORK5CYII="
      )
    )
    let photo = dir.appendingPathComponent("tongcut-m2-xctest.png")
    try png.write(to: photo)
    let bridge = IosMediaBridge(messenger: DummyMessenger())
    let expectation = expectation(description: "photos image save")
    var outcome: Result<String, Error>?
    bridge.savePhotoToPhotos(path: photo.path) { result in
      outcome = result
      expectation.fulfill()
    }
    wait(for: [expectation], timeout: 60)
    let identifier = try XCTUnwrap(outcome).get()
    XCTAssertFalse(identifier.isEmpty)
  }

  func testSavePhotoRefusesNonImage() throws {
    let bridge = IosMediaBridge(messenger: DummyMessenger())
    let expectation = expectation(description: "photos refusal")
    var outcome: Result<String, Error>?
    bridge.savePhotoToPhotos(path: "/exports/clip.mp4") { result in
      outcome = result
      expectation.fulfill()
    }
    wait(for: [expectation], timeout: 10)
    XCTAssertThrowsError(try XCTUnwrap(outcome).get())
  }

  func testImportDestinationNaming() throws {
    let dir = FileManager.default.temporaryDirectory
      .appendingPathComponent("tongcut-k1-names-\(UUID().uuidString)")
    try FileManager.default.createDirectory(
      at: dir, withIntermediateDirectories: true
    )
    defer { try? FileManager.default.removeItem(at: dir) }

    let first = IosMediaBridge.importDestination(
      in: dir, suggestedName: "IMG_0001.MOV", type: nil
    )
    XCTAssertEqual(first.lastPathComponent, "IMG_0001.MOV")
    try Data([1]).write(to: first)
    let second = IosMediaBridge.importDestination(
      in: dir, suggestedName: "IMG_0001.MOV", type: nil
    )
    XCTAssertEqual(second.lastPathComponent, "IMG_0001-1.MOV")
    let unnamed = IosMediaBridge.importDestination(
      in: dir, suggestedName: nil, type: .mpeg4Movie
    )
    XCTAssertEqual(unnamed.pathExtension, "mp4")
  }
}

/// Minimal messenger so the bridge can be constructed in tests
/// without a Flutter engine; only saveExportToPhotos is exercised.
private final class DummyMessenger: NSObject, FlutterBinaryMessenger {
  func send(onChannel channel: String, message: Data?) {}
  func send(
    onChannel channel: String, message: Data?,
    binaryReply callback: FlutterBinaryReply?
  ) {}
  func setMessageHandlerOnChannel(
    _ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?
  ) -> FlutterBinaryMessengerConnection {
    0
  }
  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}
