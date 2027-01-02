package au.parmtech.tongcut

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.view.DragEvent
import android.provider.MediaStore
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * TongCut Android entry point (J2 native bridge).
 *
 * Method channel `au.parmtech.tongcut/native_media` (contract in
 * lib/editor/android_media.dart):
 *  - nativePaths: bundled-FFmpeg + app-private directories.
 *  - pickMedia {gallery}: system gallery (photo picker on API 33+,
 *    document picker before that) or system file picker; picked
 *    content is copied into app-private imports and the file paths
 *    are returned (empty list = user cancelled). No storage
 *    permission is requested on any API level.
 *  - publishExport {path, displayName}: copy a finished export to
 *    Movies/TongCut in the gallery (MediaStore, API 29+).
 *  - exportBackgroundStart/Update/Stop (export-completion):
 *    foreground-service keeper + progress notification while
 *    the export queue is active.
 *  - publishPhoto {path, displayName} (M2): copy a finished photo
 *    export to Pictures/TongCut (MediaStore Images, API 29+).
 *  - nativePaths also reports appSupportDir/draftsDir (M2):
 *    persistent internal storage, never temp.
 *
 * Method channel `au.parmtech.tongcut/decoder_texture`
 * (decoder-texture slice, DecoderTextureBridge.kt): MediaPlayer
 * hardware decode into a SurfaceProducer texture for identity-graph
 * preview; selection/fallback in lib/preview/frame_source.dart.
 *
 * Method channel `au.parmtech.tongcut/share` (share/loop slice,
 * contract in lib/share/share_sheet.dart): shareFile {path,
 * mimeType, subject, text} presents the ACTION_SEND chooser with
 * a FileProvider content URI for a finished export/template file.
 *
 * Method channel `au.parmtech.tongcut/voice_recorder` (N4e,
 * contract in lib/editor/voice_recorder.dart): start/stop/cancel
 * microphone capture to an app-private AAC .m4a. RECORD_AUDIO is
 * requested only when the user taps Record.
 */
class MainActivity : FlutterActivity() {

    private val bridge by lazy { AndroidMediaBridge(applicationContext) }
    private val decoderTextureBridge = DecoderTextureBridge()

    // M1 preview audio: plays the rendered preview mix WAV.
    private var previewPlayer: MediaPlayer? = null

    private fun stopPreviewAudio() {
        previewPlayer?.let {
            try { if (it.isPlaying) it.stop() } catch (_: Exception) {}
            it.release()
        }
        previewPlayer = null
    }
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private var pendingPick: MethodChannel.Result? = null
    // Slice B link/copy: mode + detailed-result shape for the
    // in-flight pick.
    private var pendingPickMode: String = "copied"
    private var pendingPickDetailed: Boolean = false

    // N4e voiceover recorder state.
    private var voiceRecorder: MediaRecorder? = null
    private var voiceFile: File? = null
    private var voiceStartedAtMs: Long = 0
    private var pendingRecordStart: MethodChannel.Result? = null

    private fun releaseVoiceRecorder(deleteFile: Boolean) {
        voiceRecorder?.let {
            try { it.stop() } catch (_: Exception) {}
            it.release()
        }
        voiceRecorder = null
        if (deleteFile) voiceFile?.delete()
        if (deleteFile) voiceFile = null
    }

    private fun beginVoiceRecording(result: MethodChannel.Result) {
        try {
            val dir = File(filesDir, "voiceover").apply { mkdirs() }
            val file = File(dir, "voiceover-${System.currentTimeMillis()}.m4a")
            @Suppress("DEPRECATION")
            val recorder = if (Build.VERSION.SDK_INT >= 31) {
                MediaRecorder(applicationContext)
            } else {
                MediaRecorder()
            }
            recorder.setAudioSource(MediaRecorder.AudioSource.MIC)
            recorder.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            recorder.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            recorder.setAudioSamplingRate(48000)
            recorder.setAudioEncodingBitRate(128000)
            recorder.setAudioChannels(1)
            recorder.setOutputFile(file.absolutePath)
            recorder.prepare()
            recorder.start()
            voiceRecorder = recorder
            voiceFile = file
            voiceStartedAtMs = System.currentTimeMillis()
            result.success(null)
        } catch (e: Exception) {
            releaseVoiceRecorder(deleteFile = true)
            result.error(
                "voice_recorder",
                "Microphone recording failed to start: ${e.message}",
                null,
            )
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != REQUEST_RECORD_AUDIO) return
        val pending = pendingRecordStart
        pendingRecordStart = null
        if (pending == null) return
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) {
            beginVoiceRecording(pending)
        } else {
            pending.error(
                "voice_recorder",
                "Microphone permission was denied, so nothing was " +
                    "recorded. Allow microphone access or import a " +
                    "voice file instead.",
                null,
            )
        }
    }

    // FlutterActivity extends android.app.Activity (not
    // ComponentActivity), so the picker uses the classic
    // startActivityForResult/onActivityResult pair.
    @Deprecated("Deprecated in Java")
    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: Intent?,
    ) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != REQUEST_PICK) return
        val pending = pendingPick
        pendingPick = null
        if (pending == null) return
        if (resultCode != Activity.RESULT_OK || data == null) {
            // User cancelled: empty list, not an error.
            pending.success(emptyList<String>())
            return
        }
        val uris = extractUris(data)
        if (uris.isEmpty()) {
            pending.success(emptyList<String>())
            return
        }
        val detailed = pendingPickDetailed
        val linked = pendingPickMode == "linked"
        val grantFlags = data.flags and
            (Intent.FLAG_GRANT_READ_URI_PERMISSION or
                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION)
        ioExecutor.execute {
            try {
                if (!detailed) {
                    val paths = uris.map {
                        bridge.copyUriToImports(it).absolutePath
                    }
                    runOnUiThread { pending.success(paths) }
                    return@execute
                }
                val items = uris.map { uri ->
                    if (linked) {
                        // Persist the read grant so the link
                        // survives relaunch. If the provider
                        // refuses persistence, fall back to an
                        // honest copy and SAY copied.
                        val persisted = try {
                            contentResolver.takePersistableUriPermission(
                                uri,
                                Intent.FLAG_GRANT_READ_URI_PERMISSION,
                            )
                            true
                        } catch (_: Exception) {
                            false
                        }
                        if (persisted) {
                            mapOf<String, Any?>(
                                "path" to bridge
                                    .stageLinkedWorkingCopy(uri)
                                    .absolutePath,
                                "mode" to "linked",
                                "linkUri" to uri.toString(),
                                "displayName" to
                                    bridge.displayNameFor(uri),
                            )
                        } else {
                            mapOf<String, Any?>(
                                "path" to bridge.copyUriToImports(uri)
                                    .absolutePath,
                                "mode" to "copied",
                                "linkUri" to null,
                                "displayName" to
                                    bridge.displayNameFor(uri),
                            )
                        }
                    } else {
                        mapOf<String, Any?>(
                            "path" to bridge.copyUriToImports(uri)
                                .absolutePath,
                            "mode" to "copied",
                            "linkUri" to null,
                            "displayName" to bridge.displayNameFor(uri),
                        )
                    }
                }
                @Suppress("UNUSED_EXPRESSION")
                grantFlags
                runOnUiThread { pending.success(items) }
            } catch (e: Exception) {
                runOnUiThread {
                    pending.error("import_failed", e.message, null)
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
    }

    override fun onDestroy() {
        decoderTextureBridge.releaseAll()
        stopPreviewAudio()
        releaseVoiceRecorder(deleteFile = true)
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "nativePaths" -> result.success(bridge.nativePaths())
                "probeMedia" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("probe_failed", "No path given", null)
                    } else {
                        ioExecutor.execute {
                            try {
                                val info = bridge.probeMedia(path)
                                runOnUiThread { result.success(info) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "probe_failed", e.message, null,
                                    )
                                }
                            }
                        }
                    }
                }
                "pickMedia", "pickMediaDetailed" -> {
                    if (pendingPick != null) {
                        result.error(
                            "pick_in_progress",
                            "A media pick is already in progress",
                            null,
                        )
                    } else {
                        pendingPick = result
                        pendingPickDetailed =
                            call.method == "pickMediaDetailed"
                        pendingPickMode =
                            call.argument<String>("mode") ?: "copied"
                        val gallery =
                            call.argument<Boolean>("gallery") ?: true
                        try {
                            startActivityForResult(
                                pickIntent(
                                    gallery,
                                    linked = pendingPickMode == "linked",
                                ),
                                REQUEST_PICK,
                            )
                        } catch (e: Exception) {
                            pendingPick = null
                            result.error("pick_failed", e.message, null)
                        }
                    }
                }
                "resolveLinkedMedia" -> {
                    val linkUri = call.argument<String>("linkUri")
                    if (linkUri.isNullOrEmpty()) {
                        result.success(null)
                    } else {
                        ioExecutor.execute {
                            try {
                                val path = bridge.stageLinkedWorkingCopy(
                                    Uri.parse(linkUri),
                                ).absolutePath
                                runOnUiThread { result.success(path) }
                            } catch (_: Exception) {
                                // Broken link: null, Dart surfaces
                                // missing-media + relink.
                                runOnUiThread { result.success(null) }
                            }
                        }
                    }
                }
                "publishExport", "publishPhoto" -> {
                    val photo = call.method == "publishPhoto"
                    val path = call.argument<String>("path")
                    val displayName =
                        call.argument<String>("displayName")
                            ?: if (photo) {
                                "tongcut-photo.png"
                            } else {
                                "tongcut-export.mp4"
                            }
                    if (path.isNullOrEmpty()) {
                        result.error(
                            "publish_failed",
                            "No export path given",
                            null,
                        )
                    } else {
                        ioExecutor.execute {
                            try {
                                val uri = if (photo) {
                                    bridge.publishPhoto(path, displayName)
                                } else {
                                    bridge.publishExport(path, displayName)
                                }
                                runOnUiThread { result.success(uri) }
                            } catch (e: Exception) {
                                runOnUiThread {
                                    result.error(
                                        "publish_failed", e.message, null,
                                    )
                                }
                            }
                        }
                    }
                }
                "exportBackgroundStart" -> {
                    ExportForegroundService.start(
                        applicationContext,
                        call.argument<String>("title") ?: "Exporting",
                    )
                    result.success(null)
                }
                "exportBackgroundUpdate" -> {
                    ExportForegroundService.update(
                        applicationContext,
                        call.argument<Double>("progress") ?: -1.0,
                        call.argument<String>("detail")
                            ?: "TongCut export in progress",
                    )
                    result.success(null)
                }
                "exportBackgroundStop" -> {
                    ExportForegroundService.stop(applicationContext)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        registerShareSheet(flutterEngine)
        registerPreviewAudio(flutterEngine)
        registerVoiceRecorder(flutterEngine)
        decoderTextureBridge.register(flutterEngine)
        registerFileDrop(flutterEngine)
        registerNativeCrash(flutterEngine)
    }

    /**
     * Slice C (9.4) native crash capture
     * (au.parmtech.tongcut/native_crash, contract in
     * lib/settings/native_crash.dart). Dart arms it with the
     * crash-log directory only when the user opted in. Captures
     * uncaught Kotlin/Java exceptions: writes one bounded raw
     * file, then chains to the previous handler so crash
     * behaviour is unchanged. Slice K adds NDK signal capture
     * (libtongcut_crash.so) for native crashes under the same
     * consent; Dart redacts/bounds/groups at next launch.
     */
    @Volatile private var nativeCrashDir: File? = null
    @Volatile private var nativeCrashArmed: Boolean = false
    private var previousCrashHandler: Thread.UncaughtExceptionHandler? = null

    // Slice K (9.4) NDK signal handler (cpp/tongcut_crash.cpp).
    // Loaded lazily and guarded: if the .so is missing for this
    // ABI/build, Java-exception capture still works and the
    // install result stays honest (Dart labels native capture
    // unavailable only when the whole install fails).
    private external fun nativeCrashInstall(
        directory: String,
        enabled: Boolean,
    ): Boolean

    private var nativeCrashLibLoaded: Boolean? = null

    private fun armNdkCrashHandler(directory: String, enabled: Boolean) {
        try {
            if (nativeCrashLibLoaded == null) {
                nativeCrashLibLoaded = try {
                    System.loadLibrary("tongcut_crash")
                    true
                } catch (_: Throwable) {
                    false
                }
            }
            if (nativeCrashLibLoaded == true) {
                nativeCrashInstall(directory, enabled)
            }
        } catch (_: Throwable) {
            // Capture must never break startup or the toggle.
        }
    }

    private fun registerNativeCrash(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "au.parmtech.tongcut/native_crash",
        ).setMethodCallHandler { call, result ->
            if (call.method != "install") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val directory = call.argument<String>("directory")
            val enabled = call.argument<Boolean>("enabled") ?: false
            if (!enabled) {
                nativeCrashArmed = false
                armNdkCrashHandler(directory ?: "", false)
                result.success(true)
                return@setMethodCallHandler
            }
            if (directory.isNullOrEmpty()) {
                result.success(false)
                return@setMethodCallHandler
            }
            try {
                val dir = File(directory)
                dir.mkdirs()
                nativeCrashDir = dir
                if (previousCrashHandler == null) {
                    previousCrashHandler =
                        Thread.getDefaultUncaughtExceptionHandler()
                    Thread.setDefaultUncaughtExceptionHandler { thread, error ->
                        if (nativeCrashArmed) {
                            try {
                                val detail = StringBuilder()
                                detail.append("kind=uncaught-exception\n")
                                detail.append(error.javaClass.name)
                                detail.append(": ")
                                detail.append(error.message ?: "")
                                detail.append("\n")
                                for (frame in error.stackTrace.take(40)) {
                                    detail.append(frame.toString())
                                    detail.append("\n")
                                }
                                val file = File(
                                    nativeCrashDir,
                                    "native-crash-" +
                                        System.currentTimeMillis() + ".txt",
                                )
                                file.writeText(
                                    detail.toString().take(16384),
                                )
                            } catch (_: Exception) {
                                // Capture must never mask the crash.
                            }
                        }
                        val previous = previousCrashHandler
                        if (previous != null) {
                            previous.uncaughtException(thread, error)
                        } else {
                            android.os.Process.killProcess(
                                android.os.Process.myPid(),
                            )
                        }
                    }
                }
                nativeCrashArmed = true
                armNdkCrashHandler(dir.absolutePath, true)
                result.success(true)
            } catch (_: Exception) {
                result.success(false)
            }
        }
    }

    // Share sheet: ACTION_SEND chooser for one finished file.
    // The file is exposed only as a FileProvider content URI with
    // a temporary read grant to the app the user picks; the result
    // is true once the chooser is presented (the user may cancel —
    // that is not claimed as a completed share).
    /**
     * Slice 8 OS file drag-drop (au.parmtech.tongcut/file_drop):
     * files dragged from another app (tablet multi-window / Files)
     * are copied into app-private imports — with the drag
     * permission grant — and reported to Dart, which probes and
     * validates like a picked import. Copy failures are counted
     * as nativeRefused, never silently dropped.
     */
    private fun registerFileDrop(flutterEngine: FlutterEngine) {
        val channel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "au.parmtech.tongcut/file_drop"
        )
        window.decorView.setOnDragListener { _, event ->
            when (event.action) {
                DragEvent.ACTION_DRAG_STARTED -> {
                    val description = event.clipDescription
                    var accepted = false
                    if (description != null) {
                        for (i in 0 until description.mimeTypeCount) {
                            val type = description.getMimeType(i)
                            if (type.startsWith("video/") ||
                                type.startsWith("audio/") ||
                                type.startsWith("image/") ||
                                type == "application/octet-stream"
                            ) {
                                accepted = true
                            }
                        }
                    }
                    accepted
                }
                DragEvent.ACTION_DRAG_ENTERED -> {
                    channel.invokeMethod(
                        "dragState", mapOf("active" to true)
                    )
                    true
                }
                DragEvent.ACTION_DRAG_EXITED, DragEvent.ACTION_DRAG_ENDED -> {
                    channel.invokeMethod(
                        "dragState", mapOf("active" to false)
                    )
                    true
                }
                DragEvent.ACTION_DROP -> {
                    if (Build.VERSION.SDK_INT >= 24) {
                        requestDragAndDropPermissions(event)
                    }
                    val uris = mutableListOf<Uri>()
                    val clip = event.clipData
                    if (clip != null) {
                        for (i in 0 until clip.itemCount) {
                            clip.getItemAt(i).uri?.let { uris.add(it) }
                        }
                    }
                    ioExecutor.execute {
                        val paths = mutableListOf<String>()
                        var refused = 0
                        for (uri in uris) {
                            try {
                                paths.add(
                                    bridge.copyUriToImports(uri).absolutePath
                                )
                            } catch (e: Exception) {
                                refused++
                            }
                        }
                        runOnUiThread {
                            channel.invokeMethod(
                                "filesDropped",
                                mapOf(
                                    "paths" to paths,
                                    "nativeRefused" to refused
                                )
                            )
                        }
                    }
                    true
                }
                else -> false
            }
        }
    }

    private fun registerShareSheet(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SHARE_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "shareFile" -> {
                    val path = call.argument<String>("path")
                    val mimeType = call.argument<String>("mimeType")
                        ?: "application/octet-stream"
                    val subject = call.argument<String>("subject")
                    val text = call.argument<String>("text")
                    if (path.isNullOrEmpty()) {
                        result.error("share", "No file path given", null)
                    } else {
                        try {
                            val file = File(path)
                            if (!file.exists() || file.length() == 0L) {
                                result.error(
                                    "share",
                                    "File does not exist or is empty: $path",
                                    null,
                                )
                            } else {
                                val uri = FileProvider.getUriForFile(
                                    this,
                                    "$packageName.fileprovider",
                                    file,
                                )
                                val send = Intent(Intent.ACTION_SEND).apply {
                                    type = mimeType
                                    putExtra(Intent.EXTRA_STREAM, uri)
                                    if (!subject.isNullOrEmpty()) {
                                        putExtra(Intent.EXTRA_SUBJECT, subject)
                                    }
                                    if (!text.isNullOrEmpty()) {
                                        putExtra(Intent.EXTRA_TEXT, text)
                                    }
                                    addFlags(
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION,
                                    )
                                }
                                startActivity(
                                    Intent.createChooser(
                                        send,
                                        subject ?: "Share",
                                    ),
                                )
                                result.success(true)
                            }
                        } catch (e: Exception) {
                            result.error("share", e.message, null)
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    // N4e voiceover: start/stop/cancel microphone capture.
    private fun registerVoiceRecorder(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            VOICE_RECORDER_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    if (voiceRecorder != null || pendingRecordStart != null) {
                        result.error(
                            "voice_recorder",
                            "A voiceover recording is already in progress.",
                            null,
                        )
                    } else if (
                        checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
                        PackageManager.PERMISSION_GRANTED
                    ) {
                        beginVoiceRecording(result)
                    } else {
                        pendingRecordStart = result
                        requestPermissions(
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            REQUEST_RECORD_AUDIO,
                        )
                    }
                }
                "stop" -> {
                    val file = voiceFile
                    if (voiceRecorder == null || file == null) {
                        result.error(
                            "voice_recorder",
                            "No voiceover recording is in progress.",
                            null,
                        )
                    } else {
                        val durationMs =
                            System.currentTimeMillis() - voiceStartedAtMs
                        releaseVoiceRecorder(deleteFile = false)
                        voiceFile = null
                        if (!file.exists() || file.length() == 0L) {
                            result.error(
                                "voice_recorder",
                                "Voiceover recording produced no audio; " +
                                    "nothing was added.",
                                null,
                            )
                        } else {
                            result.success(
                                mapOf(
                                    "path" to file.absolutePath,
                                    "durationMs" to durationMs,
                                ),
                            )
                        }
                    }
                }
                "cancel" -> {
                    releaseVoiceRecorder(deleteFile = true)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    // Registered from configureFlutterEngine via registerPreviewAudio.
    private fun registerPreviewAudio(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            PREVIEW_AUDIO_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "play" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("preview_audio", "No path given", null)
                    } else {
                        try {
                            stopPreviewAudio()
                            val player = MediaPlayer()
                            player.setAudioAttributes(
                                AudioAttributes.Builder()
                                    .setUsage(AudioAttributes.USAGE_MEDIA)
                                    .setContentType(
                                        AudioAttributes.CONTENT_TYPE_MUSIC,
                                    )
                                    .build(),
                            )
                            player.setDataSource(path)
                            player.setOnCompletionListener {
                                stopPreviewAudio()
                            }
                            player.prepare()
                            player.start()
                            previewPlayer = player
                            result.success(null)
                        } catch (e: Exception) {
                            stopPreviewAudio()
                            result.error("preview_audio", e.message, null)
                        }
                    }
                }
                "stop" -> {
                    stopPreviewAudio()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun pickIntent(gallery: Boolean, linked: Boolean = false): Intent {
        // Linked imports need a persistable URI grant, which
        // the photo picker does not offer: use the document
        // picker (gallery providers appear there too).
        if (gallery && !linked && Build.VERSION.SDK_INT >= 33) {
            // System photo picker: images + videos, no permission.
            // No MIME type: the photo picker offers images + videos.
            return Intent(MediaStore.ACTION_PICK_IMAGES).apply {
                putExtra(MediaStore.EXTRA_PICK_IMAGES_MAX, MAX_PICK)
            }
        }
        // Document picker (gallery providers show up here too on
        // older Android; Files mode also allows audio).
        return Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(
                Intent.EXTRA_MIME_TYPES,
                if (gallery) {
                    arrayOf("video/*", "image/*")
                } else {
                    arrayOf("video/*", "image/*", "audio/*")
                },
            )
            putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
            if (linked) {
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION,
                )
            }
        }
    }

    private fun extractUris(data: Intent): List<Uri> {
        val uris = mutableListOf<Uri>()
        val clip = data.clipData
        if (clip != null) {
            for (i in 0 until clip.itemCount) {
                clip.getItemAt(i).uri?.let { uris.add(it) }
            }
        }
        if (uris.isEmpty()) data.data?.let { uris.add(it) }
        return uris.take(MAX_PICK)
    }

    companion object {
        const val CHANNEL = "au.parmtech.tongcut/native_media"
        const val PREVIEW_AUDIO_CHANNEL =
            "au.parmtech.tongcut/preview_audio"
        const val MAX_PICK = 20
        const val REQUEST_PICK = 4102
        const val VOICE_RECORDER_CHANNEL =
            "au.parmtech.tongcut/voice_recorder"
        const val REQUEST_RECORD_AUDIO = 4103
        const val SHARE_CHANNEL = "au.parmtech.tongcut/share"
    }
}
