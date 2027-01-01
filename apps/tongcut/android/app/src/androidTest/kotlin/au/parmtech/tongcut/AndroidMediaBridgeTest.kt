package au.parmtech.tongcut

import android.content.Context
import android.net.Uri
import android.os.Build
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith
import java.io.File

/**
 * Instrumented proof for J2 on an emulator (CI) or device:
 *  1. The bundled FFmpeg executables + LGPL libraries were extracted
 *     to the native library directory and actually run from the app
 *     process (version, MediaCodec encoders, synthetic encode with
 *     h264_mediacodec, ffprobe of the result).
 *  2. A finished export publishes to Movies/TongCut in the gallery
 *     and can be copied back through the import path byte-for-byte.
 *  3. M2: drafts live in app-support (`filesDir/drafts`, never
 *     cache/temp) and a finished photo publishes to
 *     Pictures/TongCut, copyable back byte-for-byte.
 *
 * Emulator evidence is NOT real-device evidence; docs/DEVICE_MATRIX.md
 * keeps the device rows NOT RUN until a physical device run exists.
 */
@RunWith(AndroidJUnit4::class)
class AndroidMediaBridgeTest {

    private val context: Context =
        ApplicationProvider.getApplicationContext()
    private val bridge = AndroidMediaBridge(context)

    private fun runBundled(binary: String, vararg args: String): String {
        val paths = bridge.nativePaths()
        val libDir = paths["nativeLibraryDir"] as String
        val process = ProcessBuilder(listOf("$libDir/$binary") + args)
            .redirectErrorStream(true)
            .apply {
                environment()["LD_LIBRARY_PATH"] = libDir
            }
            .start()
        val output = process.inputStream.bufferedReader().readText()
        val exit = process.waitFor()
        assertEquals(
            "$binary ${args.joinToString(" ")} failed:\n$output",
            0, exit,
        )
        return output
    }

    @Test
    fun bundledFfmpegLibrariesExtractedAndExecutable() {
        val libDir = bridge.nativePaths()["nativeLibraryDir"] as String
        for (lib in listOf(
            "libffmpeg.so", "libffprobe.so", "libavcodec.so",
            "libavformat.so", "libavfilter.so", "libavdevice.so",
            "libavutil.so",
            "libswscale.so", "libswresample.so",
        )) {
            assertTrue(
                "missing bundled $lib in $libDir",
                File(libDir, lib).isFile,
            )
        }
        val version = runBundled("libffmpeg.so", "-hide_banner", "-version")
        assertTrue(version, version.contains("ffmpeg version"))
        // LGPL posture of the shipped build, from the binary itself.
        val buildConf = runBundled(
            "libffmpeg.so", "-hide_banner", "-buildconf",
        )
        assertTrue(buildConf, buildConf.contains("--disable-gpl"))
        assertTrue(buildConf, buildConf.contains("--disable-nonfree"))
        assertTrue(
            buildConf,
            !buildConf.contains("--enable-libx264") &&
                !buildConf.contains("--enable-libx265"),
        )
        val encoders = runBundled(
            "libffmpeg.so", "-hide_banner", "-encoders",
        )
        assertTrue(encoders, encoders.contains("h264_mediacodec"))
        assertTrue(encoders, encoders.contains("aac"))
    }

    @Test
    fun bundledFfmpegSyntheticExportAndProbe() {
        val out = File(bridge.exportsDir, "instrumented-export.mp4")
        out.delete()
        // Synthetic source (lavfi) -> filter -> H.264 + AAC MP4:
        // the Android export path end to end, minus UI. Encoder
        // policy mirrors the product: h264_mediacodec first, but
        // exit 0 is not proof -- on the CI emulator it writes an
        // audio-only MP4 (exact unmasked evidence 2027-01-01), so
        // require a probed h264 stream and fall back to the
        // bundled LGPL libopenh264.
        fun encode(encoder: String): String {
            runBundled(
                "libffmpeg.so",
                "-y", "-v", "error",
                "-f", "lavfi",
                "-i", "testsrc2=size=320x240:rate=30:duration=2",
                "-f", "lavfi",
                "-i", "sine=frequency=440:sample_rate=48000:duration=2",
                "-vf", "scale=320:240,format=yuv420p",
                "-c:v", encoder, "-b:v", "800k",
                "-c:a", "aac", "-shortest",
                out.absolutePath,
            )
            return runBundled(
                "libffprobe.so",
                "-v", "error",
                "-show_format", "-show_streams", "-of", "json",
                out.absolutePath,
            )
        }
        var probe = encode("h264_mediacodec")
        if (!probe.contains("\"codec_name\": \"h264\"")) {
            probe = encode("libopenh264")
        }
        assertTrue("export file missing", out.isFile)
        assertTrue("export file suspiciously small", out.length() > 10_000)
        assertTrue(probe, probe.contains("\"codec_name\": \"h264\""))
        assertTrue(probe, probe.contains("\"codec_name\": \"aac\""))
    }

    @Test
    fun publishExportToGalleryAndCopyBack() {
        // Byte content need not be a valid video for the MediaStore
        // round-trip; the encode itself is proven above.
        val payload = ByteArray(64 * 1024) { (it % 251).toByte() }
        val source = File(bridge.exportsDir, "instrumented-publish.mp4")
        source.writeBytes(payload)
        val displayName =
            "tongcut-instrumented-${System.currentTimeMillis()}.mp4"
        val published = bridge.publishExport(source.absolutePath, displayName)
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                assertTrue(published, published.startsWith("content://"))
                val copied = bridge.copyUriToImports(Uri.parse(published))
                assertTrue(copied.isFile)
                assertEquals(payload.size.toLong(), copied.length())
                assertTrue(payload.contentEquals(copied.readBytes()))
                copied.delete()
            } else {
                val file = File(published)
                assertTrue(file.isFile)
                assertTrue(payload.contentEquals(file.readBytes()))
                file.delete()
            }
        } finally {
            if (Build.VERSION.SDK_INT >= 29) {
                context.contentResolver.delete(
                    Uri.parse(published), null, null,
                )
            }
            source.delete()
        }
    }

    @Test
    fun draftsDirIsAppSupportNotCacheOrTemp() {
        val paths = bridge.nativePaths()
        val filesDir = paths["filesDir"] as String
        val cacheDir = paths["cacheDir"] as String
        assertEquals(filesDir, paths["appSupportDir"] as String)
        val drafts = paths["draftsDir"] as String
        assertEquals("$filesDir/drafts", drafts)
        assertTrue(drafts, !drafts.startsWith(cacheDir))
        assertTrue(bridge.draftsDir.isDirectory)
        // A draft written there reads back (persistence smoke).
        val draft = File(bridge.draftsDir, "instrumented-draft.tongcut")
        draft.writeText("{\"kind\":\"m2-instrumented\"}")
        assertEquals(
            "{\"kind\":\"m2-instrumented\"}", draft.readText(),
        )
        draft.delete()
    }

    @Test
    fun publishPhotoToGalleryAndCopyBack() {
        // 1x1 transparent PNG; MediaStore round-trip byte-for-byte.
        val payload = android.util.Base64.decode(
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8" +
                "Xw8AAwMCAO+ip1sAAAAASUVORK5CYII=",
            android.util.Base64.DEFAULT,
        )
        val source = File(bridge.exportsDir, "instrumented-photo.png")
        source.writeBytes(payload)
        val displayName =
            "tongcut-instrumented-${System.currentTimeMillis()}.png"
        val published = bridge.publishPhoto(source.absolutePath, displayName)
        try {
            if (Build.VERSION.SDK_INT >= 29) {
                assertTrue(published, published.startsWith("content://"))
                val copied = bridge.copyUriToImports(Uri.parse(published))
                assertTrue(copied.isFile)
                assertTrue(payload.contentEquals(copied.readBytes()))
                copied.delete()
            } else {
                val file = File(published)
                assertTrue(file.isFile)
                assertTrue(file.absolutePath.contains("Pictures"))
                assertTrue(payload.contentEquals(file.readBytes()))
                file.delete()
            }
        } finally {
            if (Build.VERSION.SDK_INT >= 29) {
                context.contentResolver.delete(
                    Uri.parse(published), null, null,
                )
            }
            source.delete()
        }
    }

    @Test
    fun publishPhotoRefusesNonImage() {
        val source = File(bridge.exportsDir, "not-a-photo.mp4")
        source.writeBytes(ByteArray(16) { 1 })
        try {
            bridge.publishPhoto(source.absolutePath, "not-a-photo.mp4")
            org.junit.Assert.fail("publishPhoto accepted an mp4")
        } catch (expected: java.io.IOException) {
            // Honest refusal, nothing published.
        } finally {
            source.delete()
        }
    }
}
