package de.letzgo.stashy.ui.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class VideoPictureTest {
    @Test fun normalFrameIsAllPicture() {
        assertEquals(VideoPicture(1920, 1080), VideoPicture.of(1920, 1080, 1f, 1920, 1080))
        assertEquals(VideoPicture(1920, 1080), VideoPicture.of(1920, 1080, 1f, null, null))
        // Pixel aspect applies (PAL DVD 16:9).
        assertEquals(1024, VideoPicture.of(720, 576, 64f / 45f, 720, 576).width)
    }

    @Test fun fourToThreeInAWideFrameIsCutToThePicture() {
        val p = VideoPicture.of(1920, 1080, 1f, 1440, 1080)
        assertEquals(1440 to 1080, p.width to p.height)
        assertEquals(0.75f, p.shareX, 0.0001f)
        assertEquals(1f, p.shareY, 0.0001f)
    }

    @Test fun missingCropOfTheCodedHeight() {
        val p = VideoPicture.of(1920, 1088, 1f, 1920, 1080)
        assertEquals(1920 to 1080, p.width to p.height)
        assertTrue(!p.fillsFrame)
    }

    @Test fun scaledOrSmallerFramesStayWhole() {
        assertTrue(VideoPicture.of(1920, 1080, 1f, 1280, 720).fillsFrame)
        assertTrue(VideoPicture.of(1280, 720, 1f, 1920, 1080).fillsFrame)
    }
}
