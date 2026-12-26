package au.parmtech.tongcut

import android.app.Activity
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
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
 *  - publishPhoto {path, displayName} (M2): copy a finished photo
 *    export to Pictures/TongCut (MediaStore Images, API 29+).
 *  - nativePaths also reports appSupportDir/draftsDir (M2):
 *    persistent internal storage, never temp.
 */
class MainActivity : FlutterActivity() {

    private val bridge by lazy { AndroidMediaBridge(applicationContext) }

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
        ioExecutor.execute {
            try {
                val paths = uris.map {
                    bridge.copyUriToImports(it).absolutePath
                }
                runOnUiThread { pending.success(paths) }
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
        stopPreviewAudio()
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
                "pickMedia" -> {
                    if (pendingPick != null) {
                        result.error(
                            "pick_in_progress",
                            "A media pick is already in progress",
                            null,
                        )
                    } else {
                        pendingPick = result
                        val gallery =
                            call.argument<Boolean>("gallery") ?: true
                        try {
                            startActivityForResult(pickIntent(gallery), REQUEST_PICK)
                        } catch (e: Exception) {
                            pendingPick = null
                            result.error("pick_failed", e.message, null)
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
                else -> result.notImplemented()
            }
        }
        registerPreviewAudio(flutterEngine)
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

    private fun pickIntent(gallery: Boolean): Intent {
        if (gallery && Build.VERSION.SDK_INT >= 33) {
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
    }
}
