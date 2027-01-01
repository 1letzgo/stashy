package de.letzgo.stashy.ui.feeds

import de.letzgo.stashy.data.ReelsModeType
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** iOS `reelsUpdateChromeAutoHide` gates ([FeedsChromeAutoHide]). */
class FeedsChromeAutoHideTest {

    @Test
    fun dragHidesInVideoModes() {
        for (mode in ReelsModeType.entries.filter { it != ReelsModeType.Pics }) {
            assertTrue(mode.name, FeedsChromeAutoHide.hidesOnDrag(mode, overlayOpen = false, zoomed = false))
        }
    }

    @Test
    fun picsNeverHides() {
        assertFalse(FeedsChromeAutoHide.hidesOnDrag(ReelsModeType.Pics, overlayOpen = false, zoomed = false))
    }

    @Test
    fun sheetOrZoomKeepsChrome() {
        assertFalse(FeedsChromeAutoHide.hidesOnDrag(ReelsModeType.Scenes, overlayOpen = true, zoomed = false))
        assertFalse(FeedsChromeAutoHide.hidesOnDrag(ReelsModeType.Scenes, overlayOpen = false, zoomed = true))
    }

    @Test
    fun oneTapBringsBackWhateverIsHidden() {
        assertTrue(FeedsChromeAutoHide.tapReveals(uiVisible = true, scrollHidden = true))
        assertTrue(FeedsChromeAutoHide.tapReveals(uiVisible = false, scrollHidden = false))
        // Hidden by a tap, then swiped on: still one tap.
        assertTrue(FeedsChromeAutoHide.tapReveals(uiVisible = false, scrollHidden = true))
    }

    @Test
    fun tapHidesOnlyWhenAllShows() {
        assertFalse(FeedsChromeAutoHide.tapReveals(uiVisible = true, scrollHidden = false))
    }
}
