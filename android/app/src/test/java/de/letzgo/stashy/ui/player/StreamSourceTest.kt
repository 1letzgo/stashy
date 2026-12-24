package de.letzgo.stashy.ui.player

import de.letzgo.stashy.data.StreamChoice
import de.letzgo.stashy.data.StreamQuality
import de.letzgo.stashy.data.StreamSourceMode
import de.letzgo.stashy.data.StreamSourcePlan
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Settings › Playback › Stream Source and Streaming Quality (#28). */
class StreamSourceTest {
    private val original = "http://stash:9999/scene/7/stream?apikey=k%2B1"
    private val hls = "http://stash:9999/scene/7/stream.m3u8?apikey=k%2B1"
    private val mp4 = "http://stash:9999/scene/7/stream.mp4?apikey=k%2B1"
    private val ladder = listOf(hls, mp4)

    @Test fun rawValuesMatchIosAndUnknownOnesFallBack() {
        assertEquals("player_source_mode", StreamSourceMode.KEY)
        assertEquals(listOf("automatic", "direct", "hls"), StreamSourceMode.entries.map { it.raw })
        assertEquals(StreamSourceMode.Automatic, StreamSourceMode.from(null))
        assertEquals(StreamSourceMode.Automatic, StreamSourceMode.from("bogus"))
        assertEquals(StreamQuality.Original, StreamQuality.from(null))
        assertEquals(StreamQuality.Original, StreamQuality.from("4k"))
        StreamQuality.entries.forEach { assertEquals(it, StreamQuality.from(it.raw)) }
    }

    @Test fun defaultsStartOnTheOriginal() {
        assertEquals(-1, StreamSourcePlan.startRung(StreamSourceMode.Automatic, StreamQuality.Original, ladder))
        assertEquals(-1, StreamSourcePlan.startRung(StreamSourceMode.Direct, StreamQuality.Original, ladder))
    }

    @Test fun hlsModeAndEverySmallerQualityStartOnHls() {
        assertEquals(0, StreamSourcePlan.startRung(StreamSourceMode.Hls, StreamQuality.Original, ladder))
        assertEquals(1, StreamSourcePlan.startRung(StreamSourceMode.Hls, StreamQuality.Original, listOf(mp4, hls)))
        for (mode in StreamSourceMode.entries) for (q in StreamQuality.entries - StreamQuality.Original) {
            assertEquals(0, StreamSourcePlan.startRung(mode, q, ladder))
        }
    }

    @Test fun withoutTranscodesTheOriginalAlwaysPlays() {
        assertEquals(-1, StreamSourcePlan.startRung(StreamSourceMode.Hls, StreamQuality.P240, emptyList()))
        assertEquals(-1, StreamSourcePlan.startRung(StreamSourceMode.Hls, StreamQuality.P240, listOf(mp4)))
    }

    @Test fun qualitySetsStashsResolutionAndKeepsTheKey() {
        assertEquals("$hls&resolution=STANDARD", StreamSourcePlan.withQuality(hls, StreamQuality.P480))
        assertEquals("$mp4&resolution=FULL_HD", StreamSourcePlan.withQuality(mp4, StreamQuality.P1080))
        val low = StreamSourcePlan.withQuality(hls, StreamQuality.P240)
        assertEquals("$hls&resolution=STANDARD_HD", StreamSourcePlan.withQuality(low, StreamQuality.P720))
        assertEquals(hls, StreamSourcePlan.withQuality(low, StreamQuality.Original))
        assertEquals(hls, StreamSourcePlan.withQuality(hls, StreamQuality.Original))
        assertEquals("file:///a/b.mp4", StreamSourcePlan.withQuality("file:///a/b.mp4", StreamQuality.P240))
    }

    @Test fun hlsIsReadFromThePath() {
        assertTrue(StreamSourcePlan.isHls(hls))
        assertFalse(StreamSourcePlan.isHls("$mp4&next=x.m3u8"))
    }

    @Test fun feedSourcesFollowTheSettings() {
        assertEquals(
            listOf(original, hls, mp4),
            StreamSourcePlan.sources(original, ladder, StreamSourceMode.Automatic, StreamQuality.Original),
        )
        assertEquals(ladder, StreamSourcePlan.sources(original, ladder, StreamSourceMode.Hls, StreamQuality.Original))
        assertEquals(
            listOf("$hls&resolution=LOW", "$mp4&resolution=LOW"),
            StreamSourcePlan.sources(original, ladder, StreamSourceMode.Direct, StreamQuality.P240),
        )
    }

    @Test fun choiceDescribesTheRunningStream() {
        assertEquals(StreamChoice.Original, StreamChoice.of(false, StreamQuality.Original))
        assertEquals(StreamChoice.Hls, StreamChoice.of(true, StreamQuality.Original))
        assertEquals(StreamChoice.P480, StreamChoice.of(true, StreamQuality.P480))
        // Picking an entry leads back to the same entry.
        for (c in StreamChoice.entries) {
            val rung = StreamSourcePlan.startRung(c.mode, c.quality, ladder)
            assertEquals(c, StreamChoice.of(rung >= 0, c.quality))
        }
    }
}
