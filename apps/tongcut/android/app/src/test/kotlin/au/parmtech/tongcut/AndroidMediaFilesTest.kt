package au.parmtech.tongcut

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** JVM unit tests for the pure Android media file rules (J2). */
class AndroidMediaFilesTest {

    @Test
    fun sanitizeKeepsNormalNames() {
        assertEquals(
            "holiday clip.mp4",
            AndroidMediaFiles.sanitizeDisplayName("holiday clip.mp4", "video/mp4"),
        )
        assertEquals(
            "IMG_0001.jpg",
            AndroidMediaFiles.sanitizeDisplayName("IMG_0001.jpg", "image/jpeg"),
        )
    }

    @Test
    fun sanitizeStripsPathsAndHostileCharacters() {
        assertEquals(
            "clip.mp4",
            AndroidMediaFiles.sanitizeDisplayName(
                "/storage/emulated/0/DCIM/clip.mp4", "video/mp4",
            ),
        )
        // Directory traversal collapses to the bare file name.
        assertEquals(
            "passwd.mp4",
            AndroidMediaFiles.sanitizeDisplayName(
                "../../etc/passwd", "video/mp4",
            ),
        )
        assertFalse(
            AndroidMediaFiles.sanitizeDisplayName(
                "a/b\\c:d*e?f.mp4", "video/mp4",
            ).contains('/'),
        )
        assertFalse(
            AndroidMediaFiles.sanitizeDisplayName(
                ".hidden.mp4", "video/mp4",
            ).startsWith("."),
        )
    }

    @Test
    fun sanitizeAddsExtensionFromMimeWhenMissing() {
        assertEquals(
            "picked-video.mp4",
            AndroidMediaFiles.sanitizeDisplayName("picked-video", "video/mp4"),
        )
        assertEquals(
            "photo.jpg",
            AndroidMediaFiles.sanitizeDisplayName("photo", "image/jpeg"),
        )
        assertEquals(
            "song.mp3",
            AndroidMediaFiles.sanitizeDisplayName("song", "audio/mpeg"),
        )
        // Unknown MIME: no invented extension, still a usable name.
        assertEquals(
            "mystery",
            AndroidMediaFiles.sanitizeDisplayName("mystery", "application/x-foo"),
        )
        assertEquals(
            "imported-media.mp4",
            AndroidMediaFiles.sanitizeDisplayName(null, "video/mp4"),
        )
        assertEquals(
            "imported-media",
            AndroidMediaFiles.sanitizeDisplayName("", null),
        )
    }

    @Test
    fun sanitizeBoundsLengthKeepingExtension() {
        val long = "a".repeat(300) + ".mp4"
        val out = AndroidMediaFiles.sanitizeDisplayName(long, "video/mp4")
        assertTrue(out.length <= 120)
        assertTrue(out.endsWith(".mp4"))
    }

    @Test
    fun uniqueFileNameDeduplicates() {
        val existing = setOf("clip.mp4", "clip (2).mp4")
        assertEquals(
            "clip (3).mp4",
            AndroidMediaFiles.uniqueFileName("clip.mp4") { it in existing },
        )
        assertEquals(
            "fresh.mp4",
            AndroidMediaFiles.uniqueFileName("fresh.mp4") { it in existing },
        )
        assertEquals(
            "noext (2)",
            AndroidMediaFiles.uniqueFileName("noext") { it == "noext" },
        )
    }

    @Test
    fun mimeMappings() {
        assertEquals("mp4", AndroidMediaFiles.extensionForMime("video/mp4"))
        assertEquals(
            "mov",
            AndroidMediaFiles.extensionForMime("video/quicktime; codecs=avc1"),
        )
        assertNull(AndroidMediaFiles.extensionForMime(null))
        assertNull(AndroidMediaFiles.extensionForMime("application/pdf"))
        assertEquals("video/mp4", AndroidMediaFiles.mimeForFileName("x.mp4"))
        assertEquals(
            "video/quicktime", AndroidMediaFiles.mimeForFileName("x.MOV"),
        )
        // Export default: unknown extension still publishes as mp4.
        assertEquals("video/mp4", AndroidMediaFiles.mimeForFileName("x.bin"))
    }

    @Test
    fun mediaStoreFromApi29() {
        assertFalse(AndroidMediaFiles.useMediaStore(28))
        assertTrue(AndroidMediaFiles.useMediaStore(29))
        assertTrue(AndroidMediaFiles.useMediaStore(35))
        assertEquals("Movies/TongCut", AndroidMediaFiles.GALLERY_RELATIVE_PATH)
    }

    @Test
    fun photoExportsPublishToPictures() {
        // M2: images go to Pictures/TongCut, videos stay Movies.
        assertEquals(
            "Pictures/TongCut", AndroidMediaFiles.PICTURES_RELATIVE_PATH,
        )
        assertEquals(
            "Pictures/TongCut",
            AndroidMediaFiles.galleryRelativePathFor("photo.png"),
        )
        assertEquals(
            "Pictures/TongCut",
            AndroidMediaFiles.galleryRelativePathFor("IMG_1.JPG"),
        )
        assertEquals(
            "Movies/TongCut",
            AndroidMediaFiles.galleryRelativePathFor("clip.mp4"),
        )
        assertTrue(AndroidMediaFiles.isImageFileName("photo.png"))
        assertTrue(AndroidMediaFiles.isImageFileName("photo.jpeg"))
        assertTrue(AndroidMediaFiles.isImageFileName("photo.webp"))
        assertFalse(AndroidMediaFiles.isImageFileName("clip.mp4"))
        // Unknown extension: not an image, never guessed.
        assertFalse(AndroidMediaFiles.isImageFileName("photo.bin"))
        assertFalse(AndroidMediaFiles.isImageFileName("photo"))
        assertTrue(AndroidMediaFiles.isImageMime("image/png"))
        assertTrue(AndroidMediaFiles.isImageMime("image/jpeg; x=1"))
        assertFalse(AndroidMediaFiles.isImageMime("video/mp4"))
        assertFalse(AndroidMediaFiles.isImageMime(null))
        assertEquals("image/png", AndroidMediaFiles.mimeForFileName("p.png"))
    }
}
