package au.parmtech.tongcut

import android.content.ContentValues
import android.content.Context
import android.graphics.BitmapFactory
import android.media.MediaMetadataRetriever
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.annotation.RequiresApi
import java.io.File
import java.io.IOException

/**
 * Android media plumbing for J2, kept out of MainActivity so the
 * instrumented test can drive it directly on an emulator/device:
 *
 *  - [nativePaths]: where Android extracted the bundled FFmpeg
 *    `libffmpeg.so`/`libffprobe.so` + LGPL libraries (jniLibs), and
 *    the app-private files/cache dirs. Dart runs the bundled
 *    executables from there; Android forbids executing code from
 *    app data directories, which is exactly why the executables
 *    ship as `.so` files in jniLibs with legacy packaging.
 *  - [copyUriToImports]: picker/gallery content is copied into
 *    app-private storage so FFmpeg gets a real path and no
 *    scoped-storage permission is ever requested.
 *  - [publishExport]: finished exports are copied to
 *    Movies/TongCut in the public gallery via MediaStore
 *    (API 29+, no permission), or the app-specific Movies folder
 *    before that. Only called after a successful encode, so a
 *    partial file never reaches the gallery.
 *  - [publishPhoto] (M2): the image twin — MediaStore Images
 *    under Pictures/TongCut (app-specific Pictures before API 29).
 *  - [draftsDir] (M2): `filesDir/drafts`. `filesDir` is Android's
 *    persistent internal app storage (the app-support equivalent):
 *    never cache/temp, never purged while the app is installed.
 *    Drafts must never fall back to a temp directory.
 */
class AndroidMediaBridge(private val context: Context) {

    fun nativePaths(): Map<String, Any> = mapOf(
        "nativeLibraryDir" to context.applicationInfo.nativeLibraryDir,
        "filesDir" to context.filesDir.absolutePath,
        "cacheDir" to context.cacheDir.absolutePath,
        "sdkInt" to Build.VERSION.SDK_INT,
        // M2 app-support: filesDir is persistent internal storage.
        "appSupportDir" to context.filesDir.absolutePath,
        "draftsDir" to draftsDir.absolutePath,
    )

    val importsDir: File
        get() = File(context.filesDir, "imports").apply { mkdirs() }

    val exportsDir: File
        get() = File(context.filesDir, "exports").apply { mkdirs() }

    /** Drafts inside app-support (M2); created on access. */
    val draftsDir: File
        get() = File(context.filesDir, "drafts").apply { mkdirs() }

    /**
     * Native metadata probe fallback (import fix): when the bundled
     * ffprobe cannot run/read on a device, Android's own retriever
     * still reports duration/dimensions/rotation/audio presence for
     * picker copies, and BitmapFactory bounds cover still images.
     * Returns null values rather than guessing.
     */
    fun probeMedia(path: String): Map<String, Any?> {
        val file = File(path)
        var durationMs: Long? = null
        var width: Int? = null
        var height: Int? = null
        var rotation: Int? = null
        var hasAudio: Boolean? = null
        var hasVideo: Boolean? = null
        var mime: String? = null
        try {
            val retriever = MediaMetadataRetriever()
            try {
                retriever.setDataSource(path)
                durationMs = retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_DURATION,
                )?.toLongOrNull()
                width = retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH,
                )?.toIntOrNull()
                height = retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT,
                )?.toIntOrNull()
                rotation = retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION,
                )?.toIntOrNull()
                hasAudio = retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO,
                )?.let { it == "yes" }
                hasVideo = retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_HAS_VIDEO,
                )?.let { it == "yes" }
                mime = retriever.extractMetadata(
                    MediaMetadataRetriever.METADATA_KEY_MIMETYPE,
                )
            } finally {
                // release() is API 29+; minSdk is 28.
                if (Build.VERSION.SDK_INT >= 29) retriever.release()
            }
        } catch (_: Exception) {
            // Fall through to image bounds below.
        }
        if (width == null || height == null) {
            try {
                val opts = BitmapFactory.Options().apply {
                    inJustDecodeBounds = true
                }
                BitmapFactory.decodeFile(path, opts)
                if (opts.outWidth > 0 && opts.outHeight > 0) {
                    width = opts.outWidth
                    height = opts.outHeight
                    mime = mime ?: opts.outMimeType
                    hasVideo = false
                }
            } catch (_: Exception) {
            }
        }
        return mapOf(
            "durationMs" to durationMs,
            "width" to width,
            "height" to height,
            "rotation" to rotation,
            "hasAudio" to hasAudio,
            "hasVideo" to hasVideo,
            "mime" to mime,
            "sizeBytes" to if (file.isFile) file.length() else null,
        )
    }

    /** Copies picked [uri] content into app-private imports. */
    fun copyUriToImports(uri: Uri): File {
        val resolver = context.contentResolver
        val mimeType = resolver.getType(uri)
        var displayName: String? = null
        resolver.query(
            uri,
            arrayOf(OpenableColumns.DISPLAY_NAME),
            null, null, null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) displayName = cursor.getString(idx)
            }
        }
        val safeName = AndroidMediaFiles.sanitizeDisplayName(
            displayName, mimeType,
        )
        val dir = importsDir
        val target = File(
            dir,
            AndroidMediaFiles.uniqueFileName(safeName) {
                File(dir, it).exists()
            },
        )
        val input = resolver.openInputStream(uri)
            ?: throw IOException("Could not open picked media: $uri")
        try {
            input.use { stream ->
                target.outputStream().use { out -> stream.copyTo(out) }
            }
        } catch (e: Exception) {
            // Never leave a truncated import behind to be probed.
            target.delete()
            throw e
        }
        if (target.length() == 0L) {
            target.delete()
            throw IOException("Picked media was empty: $safeName")
        }
        return target
    }

    /** Display name for a content [uri], or null. */
    fun displayNameFor(uri: Uri): String? {
        var displayName: String? = null
        try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null, null, null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx =
                        cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) displayName = cursor.getString(idx)
                }
            }
        } catch (_: Exception) {
        }
        return displayName
    }

    /**
     * Stages (or refreshes) the working copy of a LINKED
     * original (slice B). The project references the original
     * persistable `content://` URI; FFmpeg needs a real path,
     * so a cache copy is staged under cacheDir/linked keyed by
     * the URI hash. It is refreshed when the original's size
     * differs, and deleting it (cache clear) never breaks the
     * link — the next resolve re-stages it. Throws when the
     * original is gone / permission was revoked, so Dart can
     * surface missing-media + relink honestly.
     */
    fun stageLinkedWorkingCopy(uri: Uri): File {
        val resolver = context.contentResolver
        var size: Long? = null
        resolver.query(
            uri,
            arrayOf(OpenableColumns.SIZE),
            null, null, null,
        )?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.SIZE)
                if (idx >= 0 && !cursor.isNull(idx)) size = cursor.getLong(idx)
            }
        }
        val safeName = AndroidMediaFiles.sanitizeDisplayName(
            displayNameFor(uri), resolver.getType(uri),
        )
        val key = java.security.MessageDigest.getInstance("SHA-256")
            .digest(uri.toString().toByteArray(Charsets.UTF_8))
            .joinToString("") { "%02x".format(it) }
            .take(24)
        val dir = File(context.cacheDir, "linked").apply { mkdirs() }
        val target = File(dir, "$key-$safeName")
        if (target.isFile && target.length() > 0 &&
            (size == null || target.length() == size)) {
            return target
        }
        val input = resolver.openInputStream(uri)
            ?: throw IOException("Linked media is no longer readable: $uri")
        val temp = File(dir, "$key.tmp-${System.currentTimeMillis()}")
        try {
            input.use { stream ->
                temp.outputStream().use { out -> stream.copyTo(out) }
            }
            if (temp.length() == 0L) {
                throw IOException("Linked media was empty: $safeName")
            }
            if (target.exists()) target.delete()
            if (!temp.renameTo(target)) {
                temp.copyTo(target, overwrite = true)
                temp.delete()
            }
        } catch (e: Exception) {
            temp.delete()
            throw e
        }
        return target
    }

    /**
     * Publishes a finished video export file to the gallery.
     * Returns the MediaStore content URI (API 29+) or the file
     * path (API < 29).
     */
    fun publishExport(sourcePath: String, displayName: String): String =
        publish(sourcePath, displayName, image = false)

    /**
     * Publishes a finished photo export (PNG/JPEG) to the gallery
     * (M2): MediaStore Images under Pictures/TongCut, or the
     * app-specific Pictures folder before API 29. Refuses
     * non-image names instead of guessing a type.
     */
    fun publishPhoto(sourcePath: String, displayName: String): String {
        val safeName = AndroidMediaFiles.sanitizeDisplayName(
            displayName, AndroidMediaFiles.mimeForFileName(displayName),
        )
        if (!AndroidMediaFiles.isImageFileName(safeName)) {
            throw IOException(
                "Photo export must be an image file, got: $displayName",
            )
        }
        return publish(sourcePath, displayName, image = true)
    }

    private fun publish(
        sourcePath: String,
        displayName: String,
        image: Boolean,
    ): String {
        val source = File(sourcePath)
        if (!source.isFile || source.length() == 0L) {
            throw IOException("Export file missing or empty: $sourcePath")
        }
        val safeName = AndroidMediaFiles.sanitizeDisplayName(
            displayName, AndroidMediaFiles.mimeForFileName(displayName),
        )
        return if (AndroidMediaFiles.useMediaStore(Build.VERSION.SDK_INT)) {
            publishViaMediaStore(source, safeName, image)
        } else {
            publishToAppGallery(source, safeName, image)
        }
    }

    @RequiresApi(29)
    private fun publishViaMediaStore(
        source: File,
        safeName: String,
        image: Boolean,
    ): String {
        val resolver = context.contentResolver
        // Images go to the Images collection under Pictures/TongCut;
        // videos to the Video collection under Movies/TongCut. The
        // column names are the shared MediaColumns ones.
        val collection = if (image) {
            MediaStore.Images.Media.EXTERNAL_CONTENT_URI
        } else {
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI
        }
        val values = ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, safeName)
            put(
                MediaStore.MediaColumns.MIME_TYPE,
                AndroidMediaFiles.mimeForFileName(safeName),
            )
            put(
                MediaStore.MediaColumns.RELATIVE_PATH,
                AndroidMediaFiles.galleryRelativePathFor(safeName),
            )
            // Invisible to other apps until the copy completes.
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }
        val uri = resolver.insert(collection, values)
            ?: throw IOException("MediaStore refused the export insert")
        try {
            val out = resolver.openOutputStream(uri)
                ?: throw IOException("MediaStore gave no output stream")
            out.use { stream ->
                source.inputStream().use { it.copyTo(stream) }
            }
            values.clear()
            values.put(MediaStore.MediaColumns.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (e: Exception) {
            // No partial file in the gallery, ever.
            resolver.delete(uri, null, null)
            throw e
        }
        return uri.toString()
    }

    private fun publishToAppGallery(
        source: File,
        safeName: String,
        image: Boolean,
    ): String {
        val kind = if (image) {
            Environment.DIRECTORY_PICTURES
        } else {
            Environment.DIRECTORY_MOVIES
        }
        val base = context.getExternalFilesDir(kind)
            ?: throw IOException("No external $kind directory available")
        val dir = File(base, "TongCut").apply { mkdirs() }
        val target = File(
            dir,
            AndroidMediaFiles.uniqueFileName(safeName) {
                File(dir, it).exists()
            },
        )
        source.inputStream().use { input ->
            target.outputStream().use { input.copyTo(it) }
        }
        MediaScannerConnection.scanFile(
            context,
            arrayOf(target.absolutePath),
            arrayOf(AndroidMediaFiles.mimeForFileName(safeName)),
            null,
        )
        return target.absolutePath
    }
}
