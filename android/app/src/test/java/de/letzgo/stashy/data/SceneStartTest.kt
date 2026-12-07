package de.letzgo.stashy.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Android counterpart of iOS `PendingStartSeekTests`: an explicit start (marker, link) is where the scene starts. */
class SceneStartTest {
    private fun target(
        forcedStart: Double? = null,
        startAt: Double? = null,
        resume: Boolean = true,
        adopted: Boolean = false,
        resumeTime: Double? = null,
    ) = SceneStart.target(forcedStart, startAt, resume, adopted, resumeTime)

    // MARK: Explicit starts

    @Test fun markerTappedBeforePlaybackStartsAtTheMarker() {
        // Scene page: a marker tapped on the cover goes through startPlayback(resume = false, startAt =).
        assertEquals(754.5, target(startAt = 754.5, resume = false)!!, 0.0)
    }

    @Test fun markerStartWinsOverResumePoint() {
        assertEquals(120.0, target(startAt = 120.0, resumeTime = 900.0)!!, 0.0)
        assertEquals(120.0, target(forcedStart = 120.0, resumeTime = 900.0)!!, 0.0)
    }

    @Test fun markerAtZeroIsAnExplicitStartNotNoStart() {
        // 0 s must not fall through to the resume point.
        assertEquals(0.0, target(forcedStart = 0.0, resumeTime = 900.0)!!, 0.0)
        assertEquals(0.0, target(startAt = 0.0, resumeTime = 900.0)!!, 0.0)
    }

    @Test fun explicitStartWinsOverAdoptedMiniPlayer() {
        assertEquals(300.0, target(forcedStart = 300.0, adopted = true)!!, 0.0)
        assertEquals(0.0, target(startAt = 0.0, adopted = true)!!, 0.0)
    }

    @Test fun linkStartWinsOverMarkerTap() {
        assertEquals(42.0, target(forcedStart = 42.0, startAt = 99.0)!!, 0.0)
    }

    @Test fun negativeStartIsClampedAndInvalidIsIgnored() {
        assertEquals(0.0, target(startAt = -3.0, resumeTime = 900.0)!!, 0.0)
        assertEquals(900.0, target(startAt = Double.NaN, resumeTime = 900.0)!!, 0.0)
        assertEquals(900.0, target(forcedStart = Double.POSITIVE_INFINITY, resumeTime = 900.0)!!, 0.0)
    }

    // MARK: Resume point

    @Test fun resumePointWithoutExplicitStart() {
        assertEquals(900.0, target(resumeTime = 900.0)!!, 0.0)
    }

    @Test fun noResumeWhenNotAskedOrAdoptedOrZero() {
        assertNull(target(resume = false, resumeTime = 900.0))
        assertNull(target(adopted = true, resumeTime = 900.0))
        assertNull(target(resumeTime = 0.0))
        assertNull(target(resumeTime = null))
    }

    // MARK: Load start

    @Test fun loadStartsFromTheTopForZeroOrNoTarget() {
        assertNull(SceneStart.loadStart(null))
        assertNull(SceneStart.loadStart(0.0))
        assertEquals(12.5, SceneStart.loadStart(12.5)!!, 0.0)
    }
}
