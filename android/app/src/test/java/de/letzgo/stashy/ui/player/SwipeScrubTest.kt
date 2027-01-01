package de.letzgo.stashy.ui.player

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Same numbers as the iOS tests of `FeedSwipeScrub`. */
class SwipeScrubTest {
    private fun target(start: Double, distance: Float, width: Float, duration: Double) = SwipeScrub.target(start, distance, width, duration)

    @Test fun spansTheVideoAtMost150Seconds() {
        assertEquals(30.0, target(0.0, 200f, 400f, 60.0), 0.001)
        assertEquals(750.0, target(600.0, 400f, 400f, 1800.0), 0.001)
        assertEquals(525.0, target(600.0, -200f, 400f, 1800.0), 0.001)
    }

    @Test fun staysInsideTheVideo() {
        assertEquals(0.0, target(5.0, -400f, 400f, 60.0), 0.001)
        assertEquals(59.5, target(50.0, 400f, 400f, 60.0), 0.001)
        assertEquals(1.9, target(1.0, 400f, 400f, 2.0), 0.001)
    }

    @Test fun staysPutWithoutSizeOrLength() {
        assertEquals(5.0, target(5.0, 100f, 0f, 60.0), 0.001)
        assertEquals(5.0, target(5.0, 100f, 400f, 0.0), 0.001)
        assertEquals(5.0, target(5.0, 100f, 400f, Double.NaN), 0.001)
    }

    @Test fun onlyClearlySidewaysCounts() {
        assertTrue(SwipeScrub.isSideways(100f, 10f))
        assertTrue(SwipeScrub.isSideways(-100f, 40f))
        assertFalse(SwipeScrub.isSideways(100f, 60f))
        assertFalse(SwipeScrub.isSideways(10f, -100f))
        assertFalse(SwipeScrub.isSideways(0f, 0f))
    }

    @Test fun labelsTheDistance() {
        assertEquals("+0:30", SwipeScrub.deltaLabel(10.0, 40.0))
        assertEquals("-1:05", SwipeScrub.deltaLabel(65.0, 0.0))
        assertEquals("+0:00", SwipeScrub.deltaLabel(5.0, 5.0))
    }
}
