package au.parmtech.tongcut

import android.content.ContentValues
import android.content.Context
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
 */
class AndroidMediaBridge(private val context: Context) {

    fun nativePaths(): Map<String, Any> = mapOf(
        "nativeLibraryDir" to context.applicationInfo.nativeLibraryDir,
        "filesDir" to context.filesDir.absolutePath,
        "cacheDir" to context.cacheDir.absolutePath,
        "sdkInt" to Build.VERSION.SDK_INT,
    )

    val importsDir: File
        get() = File(context.filesDir, "imports").apply { mkdirs() }

    val exportsDir: File
        get() = File(context.filesDir, "exports").apply { mkdirs() }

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

    /**
     * Publishes a finished export file to the gallery. Returns the
     * MediaStore content URI (API 29+) or the file path (API < 29).
     */
    fun publishExport(sourcePath: String, displayName: String): String {
        val source = File(sourcePath)
        if (!source.isFile || source.length() == 0L) {
            throw IOException("Export file missing or empty: $sourcePath")
        }
        val safeName = AndroidMediaFiles.sanitizeDisplayName(
            displayName, AndroidMediaFiles.mimeForFileName(displayName),
        )
        return if (AndroidMediaFiles.useMediaStore(Build.VERSION.SDK_INT)) {
            publishViaMediaStore(source, safeName)
        } else {
            publishToAppMovies(source, safeName)
        }
    }

    @RequiresApi(29)
    private fun publishViaMediaStore(source: File, safeName: String): String {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Video.Media.DISPLAY_NAME, safeName)
            put(
                MediaStore.Video.Media.MIME_TYPE,
                AndroidMediaFiles.mimeForFileName(safeName),
            )
            put(
                MediaStore.Video.Media.RELATIVE_PATH,
                AndroidMediaFiles.GALLERY_RELATIVE_PATH,
            )
            // Invisible to other apps until the copy completes.
            put(MediaStore.Video.Media.IS_PENDING, 1)
        }
        val uri = resolver.insert(
            MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values,
        ) ?: throw IOException("MediaStore refused the export insert")
        try {
            val out = resolver.openOutputStream(uri)
                ?: throw IOException("MediaStore gave no output stream")
            out.use { stream ->
                source.inputStream().use { it.copyTo(stream) }
            }
            values.clear()
            values.put(MediaStore.Video.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
        } catch (e: Exception) {
            // No partial file in the gallery, ever.
            resolver.delete(uri, null, null)
            throw e
        }
        return uri.toString()
    }

    private fun publishToAppMovies(source: File, safeName: String): String {
        val movies = context.getExternalFilesDir(Environment.DIRECTORY_MOVIES)
            ?: throw IOException("No external Movies directory available")
        val dir = File(movies, "TongCut").apply { mkdirs() }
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
