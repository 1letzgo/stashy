package de.letzgo.stashy.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MarkerFramesTest {
    @Test fun findsTheMarkerInScreenshotAddressesOnly() {
        assertEquals("42", MarkerFrames.markerId("https://s/scene/7/scene_marker/42/screenshot"))
        assertEquals("42", MarkerFrames.markerId("https://s/sub/scene/7/scene_marker/42/screenshot?apikey=k&bust=9"))
        assertEquals("42", MarkerFrames.markerId("http://s:9999/scenemarker/42/screenshot"))
        assertNull(MarkerFrames.markerId("https://s/scene/7/scene_marker/42/preview"))
        assertNull(MarkerFrames.markerId("https://s/scene/7/screenshot?t=1"))
        assertNull(MarkerFrames.markerId("https://s/performer/42/image"))
    }

    /** Stash sends its "pending" picture with status 200 as PNG, the generated still as JPEG. */
    @Test fun placeholderIsNotTheStill() {
        assertTrue(MarkerFrames.isStill(200, "image/jpeg"))
        assertTrue(MarkerFrames.isStill(200, "Image/JPEG; charset=binary"))
        assertFalse(MarkerFrames.isStill(200, "image/png"))
        assertFalse(MarkerFrames.isStill(200, "image/PNG;x=1"))
        assertFalse(MarkerFrames.isStill(200, "text/html; charset=utf-8"))
        assertFalse(MarkerFrames.isStill(200, null))
        assertFalse(MarkerFrames.isStill(404, "image/jpeg"))
    }

    /** Only a marker's PNG is a placeholder; PNG covers and performer images stay cached. */
    @Test fun onlyMarkerPngsAreFetchedAgain() {
        val url = "https://s/scene/7/scene_marker/42/screenshot"
        assertTrue(MarkerFrames.isPlaceholder(url, "image/png"))
        assertFalse(MarkerFrames.isPlaceholder(url, "image/jpeg"))
        assertFalse(MarkerFrames.isPlaceholder(url, null))
        assertFalse(MarkerFrames.isPlaceholder("https://s/performer/42/image", "image/png"))
    }

    @Test fun framesArePerServerAndLimited() {
        val store = FrameStore<String>(2)
        store.put("A", "1", "a1")
        assertEquals("a1", store.get("A", "1"))
        assertNull(store.get("B", "1"))
        store.put("A", "2", "a2")
        store.put("A", "1", "a1 new")
        store.put("A", "3", "a3")
        assertNull(store.get("A", "2"))
        assertEquals("a1 new", store.get("A", "1"))
        store.remove("A", "1")
        assertNull(store.get("A", "1"))
        assertEquals("a3", store.get("A", "3"))
    }

    @Test fun looksAgainQuicklyAtFirstThenEveryHalfMinute() {
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 8_000L, 16_000L, 30_000L, 30_000L), (0..6).map(MarkerFrames::retryDelayMs))
        assertEquals(30_000L, MarkerFrames.retryDelayMs(500))
    }
}
