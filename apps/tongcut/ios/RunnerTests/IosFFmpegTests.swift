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
