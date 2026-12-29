package au.parmtech.tongcut

import android.media.MediaPlayer
import android.os.Build
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry

/**
 * Android decoder-texture preview (decoder-texture slice).
 *
 * Channel `au.parmtech.tongcut/decoder_texture` (contract in
 * lib/preview/frame_source.dart):
 *  - open {path, positionMs} -> {textureId, width, height}:
 *    a MediaPlayer (MediaCodec hardware decode underneath) renders
 *    into a Flutter TextureRegistry.SurfaceProducer surface; the
 *    Dart side shows it with the Texture widget and seeks it as
 *    the playhead moves. Audio is muted — preview audio is the
 *    separate rendered mix (M1), never the decoder's own track.
 *  - seek {textureId, positionMs}
 *  - dispose {textureId}
 *
 * Honest limits: Dart selection only uses this texture for
 * visually-identity graphs, because Flutter fragment shaders
 * cannot sample an external texture (see frame_source.dart).
 * This bridge is compile/CI evidence only until a real-device
 * run is recorded in docs/DEVICE_MATRIX.md — device playback,
 * seek accuracy and rotation handling are NOT RUN.
 */
class DecoderTextureBridge {

    private class Session(
        val producer: TextureRegistry.SurfaceProducer,
        val player: MediaPlayer,
    )

    private val sessions = mutableMapOf<Long, Session>()

    fun register(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "open" -> open(
                    flutterEngine,
                    call.argument<String>("path"),
                    (call.argument<Number>("positionMs")?.toLong() ?: 0L),
                    result,
                )
                "seek" -> {
                    val id = call.argument<Number>("textureId")?.toLong()
                    val positionMs =
                        call.argument<Number>("positionMs")?.toLong() ?: 0L
                    val session = id?.let { sessions[it] }
                    if (session == null) {
                        result.error(
                            "decoder_texture",
                            "No decoder texture session $id",
                            null,
                        )
                    } else {
                        try {
                            seek(session.player, positionMs)
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("decoder_texture", e.message, null)
                        }
                    }
                }
                "dispose" -> {
                    val id = call.argument<Number>("textureId")?.toLong()
                    if (id != null) release(id)
                    result.success(null)
                }
                "compositorCapabilities" -> result.success(
                    mapOf(
                        "identityDecoderTexture" to true,
                        "effectedLivePreview" to false,
                        "backend" to "MediaPlayer/SurfaceProducer",
                        "reason" to "No GL external-OES compositor yet: " +
                            "effected graphs use the labelled " +
                            "FFmpeg-still shader path " +
                            "(preview = export).",
                    ),
                )
                else -> result.notImplemented()
            }
        }
    }

    private fun open(
        flutterEngine: FlutterEngine,
        path: String?,
        positionMs: Long,
        result: MethodChannel.Result,
    ) {
        if (path.isNullOrEmpty()) {
            result.error("decoder_texture", "No path given", null)
            return
        }
        val producer = flutterEngine.renderer.createSurfaceProducer()
        val player = MediaPlayer()
        var replied = false
        fun fail(message: String?) {
            if (replied) return
            replied = true
            release(producer.id())
            result.error("decoder_texture", message, null)
        }
        try {
            sessions[producer.id()] = Session(producer, player)
            producer.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceCleanup() {
                    // Engine is tearing the surface down; the player
                    // must not keep rendering into it.
                    release(producer.id())
                }
            })
            player.setDataSource(path)
            player.setSurface(producer.surface)
            player.setVolume(0f, 0f)
            player.setOnErrorListener { _, what, extra ->
                fail("Decoder error what=$what extra=$extra")
                true
            }
            player.setOnPreparedListener { prepared ->
                if (replied) return@setOnPreparedListener
                try {
                    val width = prepared.videoWidth
                    val height = prepared.videoHeight
                    if (width > 0 && height > 0) {
                        producer.setSize(width, height)
                    }
                    seek(prepared, positionMs)
                    replied = true
                    result.success(
                        mapOf(
                            "textureId" to producer.id(),
                            "width" to width,
                            "height" to height,
                        ),
                    )
                } catch (e: Exception) {
                    fail(e.message)
                }
            }
            player.prepareAsync()
        } catch (e: Exception) {
            fail(e.message)
        }
    }

    private fun seek(player: MediaPlayer, positionMs: Long) {
        val target = positionMs.coerceAtLeast(0L)
        if (Build.VERSION.SDK_INT >= 26) {
            player.seekTo(target, MediaPlayer.SEEK_CLOSEST)
        } else {
            @Suppress("DEPRECATION")
            player.seekTo(target.toInt())
        }
    }

    private fun release(textureId: Long) {
        val session = sessions.remove(textureId) ?: return
        try {
            session.player.release()
        } catch (_: Exception) {
        }
        try {
            session.producer.release()
        } catch (_: Exception) {
        }
    }

    /** Releases every session (activity destroy). */
    fun releaseAll() {
        sessions.keys.toList().forEach { release(it) }
    }

    companion object {
        const val CHANNEL = "au.parmtech.tongcut/decoder_texture"
    }
}
