package au.parmtech.tongcut

/**
 * Pure file-name / MIME decisions for Android media import+export
 * (J2). No android.* imports on purpose: every rule here is unit
 * tested on the JVM (AndroidMediaFilesTest) without a device.
 */
object AndroidMediaFiles {

    /** Public gallery folder finished video exports publish to. */
    const val GALLERY_RELATIVE_PATH = "Movies/TongCut"

    /** Public gallery folder finished photo exports publish to (M2). */
    const val PICTURES_RELATIVE_PATH = "Pictures/TongCut"

    private val MIME_TO_EXTENSION = mapOf(
        "video/mp4" to "mp4",
        "video/quicktime" to "mov",
        "video/x-matroska" to "mkv",
        "video/webm" to "webm",
        "video/3gpp" to "3gp",
        "video/avi" to "avi",
        "video/x-msvideo" to "avi",
        "video/mpeg" to "mpg",
        "image/jpeg" to "jpg",
        "image/png" to "png",
        "image/webp" to "webp",
        "image/gif" to "gif",
        "image/heic" to "heic",
        "image/heif" to "heif",
        "audio/mpeg" to "mp3",
        "audio/mp4" to "m4a",
        "audio/x-m4a" to "m4a",
        "audio/wav" to "wav",
        "audio/x-wav" to "wav",
        "audio/flac" to "flac",
        "audio/ogg" to "ogg",
        "audio/aac" to "aac",
    )

    private val EXTENSION_TO_MIME = mapOf(
        "mp4" to "video/mp4",
        "mov" to "video/quicktime",
        "mkv" to "video/x-matroska",
        "webm" to "video/webm",
        "3gp" to "video/3gpp",
        "jpg" to "image/jpeg",
        "jpeg" to "image/jpeg",
        "png" to "image/png",
        "webp" to "image/webp",
        "gif" to "image/gif",
        "mp3" to "audio/mpeg",
        "m4a" to "audio/mp4",
        "wav" to "audio/wav",
        "flac" to "audio/flac",
        "ogg" to "audio/ogg",
        "aac" to "audio/aac",
    )

    fun extensionForMime(mimeType: String?): String? =
        mimeType?.lowercase()?.substringBefore(';')?.trim()
            ?.let { MIME_TO_EXTENSION[it] }

    fun mimeForExtension(extension: String?): String? =
        extension?.lowercase()?.removePrefix(".")
            ?.let { EXTENSION_TO_MIME[it] }

    fun mimeForFileName(fileName: String): String =
        mimeForExtension(fileName.substringAfterLast('.', ""))
            ?: "video/mp4"

    /** True when [mimeType] is an image type this app publishes. */
    fun isImageMime(mimeType: String?): Boolean =
        mimeType?.lowercase()?.substringBefore(';')?.trim()
            ?.startsWith("image/") == true

    /**
     * True when [fileName]'s extension is a known image extension
     * (M2 photo export). Unknown extensions are not images: photo
     * publishing must fail honestly rather than guess, unlike the
     * video default in [mimeForFileName].
     */
    fun isImageFileName(fileName: String): Boolean =
        isImageMime(mimeForExtension(fileName.substringAfterLast('.', "")))

    /** Gallery folder for a finished export, by kind (M2). */
    fun galleryRelativePathFor(fileName: String): String =
        if (isImageFileName(fileName)) {
            PICTURES_RELATIVE_PATH
        } else {
            GALLERY_RELATIVE_PATH
        }

    /**
     * Turns a provider-supplied display name into a safe file name
     * for app-private storage: no path separators, no leading dots,
     * bounded length, and an extension derived from [mimeType] when
     * the name has none (ffprobe/FFmpeg and the import validator key
     * off the extension). Never returns an empty name.
     */
    fun sanitizeDisplayName(displayName: String?, mimeType: String?): String {
        var name = (displayName ?: "").substringAfterLast('/')
            .substringAfterLast('\\')
            .replace(Regex("[\\u0000-\\u001F\\u007F<>:\"/\\\\|?*]"), "_")
            .trim()
            .trimStart('.')
        if (name.isEmpty()) name = "imported-media"
        val hasExtension = name.substringAfterLast('.', "").let {
            it.isNotEmpty() && it.length <= 5 && it != name
        }
        if (!hasExtension) {
            val ext = extensionForMime(mimeType)
            if (ext != null) name = "$name.$ext"
        }
        // Keep room for a " (2)" de-duplication suffix.
        if (name.length > 120) {
            val ext = name.substringAfterLast('.', "")
            name = if (ext.isNotEmpty() && ext != name) {
                name.dropLast(ext.length + 1).take(120 - ext.length - 1) +
                    "." + ext
            } else {
                name.take(120)
            }
        }
        return name
    }

    /** `clip.mp4` -> `clip (2).mp4`, `clip (3).mp4`, ... until free. */
    fun uniqueFileName(desired: String, exists: (String) -> Boolean): String {
        if (!exists(desired)) return desired
        val ext = desired.substringAfterLast('.', "")
        val stem = if (ext.isNotEmpty() && ext != desired) {
            desired.dropLast(ext.length + 1)
        } else {
            desired
        }
        var n = 2
        while (true) {
            val candidate = if (ext.isNotEmpty() && ext != desired) {
                "$stem ($n).$ext"
            } else {
                "$stem ($n)"
            }
            if (!exists(candidate)) return candidate
            n++
        }
    }

    /**
     * Where a finished export goes. API 29+ (scoped storage): public
     * MediaStore collection under Movies/TongCut, no permission.
     * Before that: app-specific external Movies folder (also no
     * permission), media-scanned so gallery apps can see it. There
     * is deliberately no legacy WRITE_EXTERNAL_STORAGE path.
     */
    fun useMediaStore(sdkInt: Int): Boolean = sdkInt >= 29
}
