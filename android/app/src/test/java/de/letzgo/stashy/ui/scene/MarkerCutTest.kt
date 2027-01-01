package de.letzgo.stashy.ui.scene

import de.letzgo.stashy.data.IdName
import de.letzgo.stashy.data.SceneMarker
import de.letzgo.stashy.ui.player.PlaybackFormat
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class MarkerCutTest {
    private val f = 1.0 / 25
    private fun near(a: Double, b: Double) = assertEquals(a, b, 1e-6)
    private fun check(cut: MarkerCut, start: Double, end: Double) { near(start, cut.start); near(end, cut.end) }

    @Test fun opensWithThirtySecondsAndNeverPastTheVideo() {
        check(MarkerCutMath.initial(100.0, null, 1000.0, f), 100.0, 130.0)
        check(MarkerCutMath.initial(990.0, null, 1000.0, f), 990.0, 1000.0)
        check(MarkerCutMath.initial(1000.0, null, 1000.0, f), 1000.0 - f, 1000.0)
        check(MarkerCutMath.initial(100.0, 112.5, 1000.0, f), 100.0, 112.5)
        // An end that is not after the start is no end; an unknown duration sets no limit.
        check(MarkerCutMath.initial(100.0, 100.0, 1000.0, f), 100.0, 130.0)
        check(MarkerCutMath.initial(100.0, null, 0.0, f), 100.0, 130.0)
    }

    @Test fun handlesStopOneFrameBeforeEachOther() {
        val cut = MarkerCut(10.0, 20.0)
        check(MarkerCutMath.moveStart(cut, 25.0, f), 20.0 - f, 20.0)
        check(MarkerCutMath.moveStart(cut, -3.0, f), 0.0, 20.0)
        check(MarkerCutMath.moveEnd(cut, 5.0, 60.0, f), 10.0, 10.0 + f)
        check(MarkerCutMath.moveEnd(cut, 99.0, 60.0, f), 10.0, 60.0)
    }

    @Test fun startAndEndHereMoveTheSelectionAlongWhenTheyCross() {
        val cut = MarkerCut(10.0, 20.0)
        check(MarkerCutMath.startHere(cut, 12.0, 60.0, f), 12.0, 20.0)
        check(MarkerCutMath.startHere(cut, 30.0, 60.0, f), 30.0, 40.0)
        check(MarkerCutMath.startHere(cut, 55.0, 60.0, f), 55.0, 60.0)
        check(MarkerCutMath.endHere(cut, 45.0, 60.0, f), 10.0, 45.0)
        check(MarkerCutMath.endHere(cut, 4.0, 60.0, f), 0.0, 4.0)
        val first = MarkerCutMath.endHere(cut, 0.0, 60.0, f)
        assertTrue(first.end > first.start && first.start >= 0)
    }

    @Test fun windowIsOneMinuteBeforeToTwoAfterAndStaysInTheVideo() {
        val w = MarkerCutMath.window(MarkerCut(600.0, 630.0), 3600.0)
        near(540.0, w.from); near(720.0, w.to)
        near(0.0, MarkerCutMath.window(MarkerCut(10.0, 40.0), 3600.0).from)
        near(3600.0, MarkerCutMath.window(MarkerCut(3590.0, 3600.0), 3600.0).to)
        near(45.0, MarkerCutMath.window(MarkerCut(10.0, 40.0), 45.0).length)
        // A long marker shows both ends.
        val long = MarkerCutMath.window(MarkerCut(600.0, 1200.0), 3600.0)
        assertTrue(long.from < 600 && long.to > 1200)
        near(3600.0, MarkerCutMath.pan(w, 99999.0, 3600.0).to)
        near(0.0, MarkerCutMath.pan(w, -99999.0, 3600.0).from)
        val seen = MarkerCutMath.reveal(w, 900.0, 3600.0)
        assertTrue(900.0 in seen.from..seen.to)
        assertEquals(w, MarkerCutMath.reveal(w, 600.0, 3600.0))
    }

    /** What the player does: the first frame at or after the position. */
    private fun shownAt(position: Double, fps: Double): Int {
        val ms = (position * 1000).toLong() / 1000.0
        return Math.ceil(ms * fps - 1e-9).toInt()
    }

    @Test fun stepsMoveExactlyOneFrameAtEveryFrameRate() {
        for (fps in listOf(23.976, 24.0, 25.0, 29.97, 30.0, 50.0, 59.94, 60.0, 120.0)) {
            val frame = MarkerCutMath.frameLength(fps)
            for (n in listOf(1, 7, 1000, 100_001)) {
                val shown = n / fps
                assertEquals(n + 1, shownAt(MarkerCutMath.step(shown, 0.0, 1, frame), fps))
                assertEquals(n - 1, shownAt(MarkerCutMath.step(shown, 0.0, -1, frame), fps))
                // The stored time finds the same frame again.
                assertEquals(n, shownAt(MarkerCutMath.toMillis(shown), fps))
                // Two quick taps: the second starts from where the first aimed.
                val first = MarkerCutMath.step(shown, 0.0, 1, frame)
                assertEquals(n + 2, shownAt(MarkerCutMath.step(null, first, 1, frame), fps))
            }
        }
        near(0.0, MarkerCutMath.step(0.0, 0.0, -1, f))
        near(1.0 / 30, MarkerCutMath.frameLength(null))
        near(1.0 / 30, MarkerCutMath.frameLength(0.0))
    }

    @Test fun framesOfOlderSeeksDoNotAnswer() {
        assertTrue(MarkerCutMath.answers(10.0, 10.0, f))
        assertTrue(MarkerCutMath.answers(10.0, 10.03, f))
        assertFalse(MarkerCutMath.answers(10.0, 9.96, f))
        assertFalse(MarkerCutMath.answers(10.0, 14.0, f))
        assertFalse(MarkerCutMath.answers(10.0, Double.NaN, f))
    }

    @Test fun touchFindsTheNearHandle() {
        fun at(x: Float, a: Float, b: Float) = MarkerCutMath.handleAt(x, a, b, 30f)
        assertEquals(MarkerCutTarget.Start, at(80f, 100f, 200f))
        assertEquals(MarkerCutTarget.End, at(190f, 100f, 200f))
        assertNull(at(150f, 100f, 200f))
        assertNull(at(20f, 100f, 200f))
        // A very short selection: each side keeps its own handle.
        assertEquals(MarkerCutTarget.Start, at(99f, 100f, 102f))
        assertEquals(MarkerCutTarget.End, at(103f, 100f, 102f))
    }

    @Test fun editKeepsATitleOfItsOwn() {
        assertEquals("New", MarkerCutMath.editedTitle("Old", "Old", "New"))
        assertEquals("New", MarkerCutMath.editedTitle(" ", "Old", "New"))
        assertEquals("Mine", MarkerCutMath.editedTitle("Mine", "Old", "New"))
        val listed = SceneMarker("1", "Old", 5.0, screenshot = "s", tags = listOf(IdName("9")))
        val updated = SceneMarker("1", "New", 6.5, 9.0, primaryTag = IdName("2", "New"))
        assertEquals(listed.copy(title = "New", seconds = 6.5, endSeconds = 9.0, primaryTag = IdName("2", "New")), listed.takingEdit(updated))
        assertEquals(listed, listed.takingEdit(updated.copy(id = "2")))
    }

    @Test fun timeLabelsLoseTheirColon() {
        assertEquals("Start Time", withoutColon("Start Time:"))
        assertEquals("Heure de début", withoutColon("Heure de début\u00A0:"))
        assertEquals("終了時間（任意）", withoutColon("終了時間（任意）："))
    }

    @Test fun exactTimeShowsMilliseconds() {
        assertEquals("1:05.120", PlaybackFormat.exactTime(65.12))
        assertEquals("1:00:00.033", PlaybackFormat.exactTime(3600.0334))
        assertEquals("0:00.000", PlaybackFormat.exactTime(-1.0))
        assertEquals("0:01.033", PlaybackFormat.exactTime(1.033))
    }
}
