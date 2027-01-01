package de.letzgo.stashy.ui.player

import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class WebVttTest {
    @Test fun parsesCuesWithHeaderIdsTagsAndSettings() {
        val vtt = "﻿WEBVTT\nKind: captions\n\nNOTE a comment\nstill note\n\n1\n00:00:01.000 --> 00:00:03.500 align:start\n<i>Hello</i> &amp; welcome\nsecond line\n\n00:05.000 --> 00:06,250\nShort form\n"
        val cues = WebVtt.parseCues(vtt)
        assertEquals(2, cues.size)
        assertEquals(1.0, cues[0].start, 1e-9)
        assertEquals(3.5, cues[0].end, 1e-9)
        assertEquals("Hello & welcome\nsecond line", cues[0].text)
        assertEquals(5.0, cues[1].start, 1e-9)
        assertEquals(6.25, cues[1].end, 1e-9)
    }

    @Test fun cueTextAtTime() {
        val cues = WebVtt.parseCues("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nA\n\n00:00:03.000 --> 00:00:04.000\nB\n")
        assertEquals("A", WebVtt.cueText(cues, 1.5))
        assertNull(WebVtt.cueText(cues, 2.5))
        assertEquals("B", WebVtt.cueText(cues, 3.0))
        assertNull(WebVtt.cueText(cues, 4.0))
    }

    @Test fun crlfAndSortedOutput() {
        val cues = WebVtt.parseCues("WEBVTT\r\n\r\n00:00:09.000 --> 00:00:10.000\r\nLate\r\n\r\n00:00:01.000 --> 00:00:02.000\r\nEarly\r\n")
        assertEquals(listOf("Early", "Late"), cues.map { it.text })
    }

    @Test fun parsesStashSpriteVtt() {
        val vtt = "WEBVTT\n\n00:00:00.000 --> 00:00:10.000\nabc_sprite.jpg#xywh=0,0,160,90\n\n00:00:10.000 --> 00:00:20.000\nabc_sprite.jpg#xywh=160,0,160,90\n\n00:00:20.000 --> 00:00:30.000\nabc_sprite.jpg#xywh=0,90,0,90\n"
        val tiles = WebVtt.parseSpriteTiles(vtt)
        assertEquals(2, tiles.size) // zero-width tile dropped
        assertEquals(SpriteTile(10.0, 20.0, 160, 0, 160, 90), tiles[1])
        assertEquals(160, WebVtt.tileAt(tiles, 15.0)?.x)
        assertEquals(0, WebVtt.tileAt(tiles, -3.0)?.x)
        assertEquals(160, WebVtt.tileAt(tiles, 999.0)?.x)
    }

    @Test fun timestamps() {
        assertEquals(3723.5, WebVtt.parseTimestamp("01:02:03.500")!!, 1e-9)
        assertEquals(63.25, WebVtt.parseTimestamp("01:03,250")!!, 1e-9)
        assertNull(WebVtt.parseTimestamp("garbage"))
    }
}

class ScrubPreviewTest {
    @Test fun portraitSpriteTileKeepsItsSize() {
        val vtt = "WEBVTT\n\n00:00:00.000 --> 00:00:05.000\nx_sprite.jpg#xywh=0,0,90,160\n\n00:00:05.000 --> 00:00:10.000\nx_sprite.jpg#xywh=90,0,90,160\n"
        val tile = WebVtt.parseSpriteTiles(vtt)[1]
        assertEquals(SpriteTile(5.0, 10.0, 90, 0, 90, 160), tile)
        assertEquals(90f / 160f, scrubPreviewAspect(tile.width to tile.height, 16f / 9f), 1e-6f)
    }

    @Test fun aspectFallsBackFromTileToVideoToSixteenNine() {
        assertEquals(4f / 3f, scrubPreviewAspect(null, 4f / 3f), 1e-6f)
        assertEquals(4f / 3f, scrubPreviewAspect(0 to 0, 4f / 3f), 1e-6f)
        assertEquals(16f / 9f, scrubPreviewAspect(null, null), 1e-6f)
        assertEquals(16f / 9f, scrubPreviewAspect(null, Float.NaN), 1e-6f)
        assertEquals(16f / 9f, scrubPreviewAspect(null, 0f), 1e-6f)
    }

    @Test fun previewSizeFollowsAspect() {
        val (lw, lh) = scrubPreviewSize(16f / 9f)
        assertEquals(120f, lw, 1e-4f); assertEquals(67.5f, lh, 1e-4f)
        val (pw, ph) = scrubPreviewSize(9f / 16f)
        assertEquals(67.5f, pw, 1e-4f); assertEquals(120f, ph, 1e-4f)
        // Extreme ratios are clamped instead of producing a sliver.
        val (ew, eh) = scrubPreviewSize(10f)
        assertTrue(ew / eh <= 2.6f + 1e-4f)
    }
}

class PlaybackFormatTest {
    @Test fun timeLikeIos() {
        assertEquals("0:00", PlaybackFormat.time(0.0))
        assertEquals("0:59", PlaybackFormat.time(59.9))
        assertEquals("10:00", PlaybackFormat.time(600.0))
        assertEquals("1:02:03", PlaybackFormat.time(3723.0))
        assertEquals("0:00", PlaybackFormat.time(Double.NaN))
        assertEquals("0:00", PlaybackFormat.time(-5.0))
    }

    @Test fun widestLabel() {
        assertEquals("0:00", PlaybackFormat.widestLabel(599.0))
        assertEquals("00:00", PlaybackFormat.widestLabel(600.0))
        assertEquals("0:00:00", PlaybackFormat.widestLabel(3600.0))
        assertEquals("00:00:00", PlaybackFormat.widestLabel(36000.0))
    }

    @Test fun speedLabels() {
        assertEquals("1×", PlaybackFormat.speedLabel(1f))
        assertEquals("0.75×", PlaybackFormat.speedLabel(0.75f))
        assertEquals("1.5×", PlaybackFormat.speedLabel(1.5f))
        assertEquals("2×", PlaybackFormat.speedLabel(2f))
    }

    @Test fun typedMarkerTimeTakesTheShownFormat() {
        for (typed in listOf("95", "1:35", "01:35", "0:01:35", "1:35.000")) assertEquals("1:35.000", PlaybackFormat.exactTime(PlaybackFormat.parseTime(typed)!!))
        for (typed in listOf("95,5", "1:35,5", "95.5")) assertEquals("1:35.500", PlaybackFormat.exactTime(PlaybackFormat.parseTime(typed)!!))
        // Leaving the field again changes nothing.
        for (ms in 1..7_300_000 step 977) PlaybackFormat.exactTime(ms / 1000.0).let { assertEquals(it, PlaybackFormat.exactTime(PlaybackFormat.parseTime(it)!!)) }
    }

    @Test fun markerTimeParse() {
        assertEquals(95.0, PlaybackFormat.parseTime("01:35")!!, 1e-9)
        assertEquals(42.5, PlaybackFormat.parseTime("42.5")!!, 1e-9)
        assertEquals(3723.0, PlaybackFormat.parseTime("1:02:03")!!, 1e-9)
        assertNull(PlaybackFormat.parseTime(""))
        assertNull(PlaybackFormat.parseTime("0:00"))
    }

    @Test fun resolutionLabels() {
        listOf(
            Triple(7680, 4320, "8K"), Triple(8192, 6144, "8K+"), Triple(7168, 3584, "7K"), Triple(6144, 3160, "6K"),
            Triple(5120, 2880, "5K"), Triple(3840, 2160, "4K"), Triple(3840, 1920, "4K"), Triple(2560, 1440, "1440p"),
            Triple(1920, 1080, "1080p"), Triple(1920, 818, "720p"), Triple(854, 480, "480p"),
            // Portrait counts like landscape.
            Triple(1080, 1920, "1080p"), Triple(4320, 7680, "8K"),
        ).forEach { (width, height, label) -> assertEquals("$width×$height", label, PlaybackFormat.resolutionLabel(width, height)) }
        assertEquals("8K", PlaybackFormat.resolutionLabel(null, 4320))
        assertEquals("4K", PlaybackFormat.resolutionLabel(0, 2160))
        assertNull(PlaybackFormat.resolutionLabel(7680, null))
        assertNull(PlaybackFormat.resolutionLabel(null, 0))
    }

    @Test fun markerLabelWindow() {
        val markers = listOf(TimeBarMarker(10.0, "A"), TimeBarMarker(200.0, "B"))
        assertNull(markerAt(markers, 5.0))
        assertEquals("A", markerAt(markers, 70.0)?.title)
        assertNull(markerAt(markers, 71.0))
        assertEquals("B", markerAt(markers, 230.0)?.title)
    }
}

class PlaybackActivityTrackerTest {
    private fun tracker(saves: MutableList<Pair<Double?, Double>>) =
        PlaybackActivityTracker(CoroutineScope(Dispatchers.Unconfined)).apply { onSave = { r, d -> saves += r to d } }

    @Test fun countsContinuousPlaybackAndSavesEvery10s() {
        val saves = mutableListOf<Pair<Double?, Double>>()
        val t = tracker(saves)
        t.setPosition(0.0, 100.0)
        for (s in 1..10) { t.setPosition(s.toDouble(), 100.0); t.tick() }
        assertEquals(1, saves.size)
        assertEquals(10.0, saves[0].second, 1e-9)
        assertEquals(10.0, saves[0].first!!, 1e-9)
    }

    @Test fun seeksDoNotCount() {
        val saves = mutableListOf<Pair<Double?, Double>>()
        val t = tracker(saves)
        t.setPosition(0.0, 100.0)
        t.setPosition(1.0, 100.0); t.tick()
        t.setPosition(50.0, 100.0); t.tick() // jump > 4 s: realigned, not counted
        t.setPosition(51.0, 100.0); t.tick()
        t.flush()
        assertEquals(2.0, saves.single().second, 1e-9)
    }

    @Test fun resumeClearedAtEnd() {
        val saves = mutableListOf<Pair<Double?, Double>>()
        val t = tracker(saves)
        t.setPosition(97.0, 100.0)
        t.setPosition(99.0, 100.0); t.tick()
        t.flush()
        assertEquals(0.0, saves.single().first!!, 1e-9)
    }

    @Test fun noSaveWithoutWatchTime() {
        val saves = mutableListOf<Pair<Double?, Double>>()
        tracker(saves).flush()
        assertTrue(saves.isEmpty())
    }

    @Test fun markerStreamsSkipResume() {
        val saves = mutableListOf<Pair<Double?, Double>>()
        val t = tracker(saves).apply { updatesResumeTime = false }
        t.setPosition(0.0, 100.0); t.setPosition(2.0, 100.0); t.tick(); t.flush()
        assertNull(saves.single().first)
    }
}

class PlayCountCreditTest {
    /** Plays from [from] for [seconds] in 0.2 s player ticks; returns how often a credit fired. */
    private fun PlayCountCredit.play(from: Double, seconds: Double, clock: DoubleArray, rate: Double = 1.0): Int {
        var fired = 0
        var t = 0.0
        if (onTime(from, true, clock[0])) fired++
        while (t < seconds - 1e-9) {
            t += 0.2; clock[0] += 0.2
            if (onTime(from + t * rate, true, clock[0])) fired++
        }
        return fired
    }

    @Test fun resumeAtFiveMinutesDoesNotCreditUntilThresholdWatched() {
        val c = PlayCountCredit(30.0)
        val clock = doubleArrayOf(1000.0)
        // Loading at 0, then the resume seek lands at 5:00.
        assertFalse(c.onTime(0.0, false, clock[0]))
        assertFalse(c.onTime(300.0, true, clock[0]))
        assertEquals(0, c.play(300.0, 29.0, clock))
        assertFalse(c.isCredited)
        assertEquals(29.0, c.watchedSeconds, 1e-6)
        assertEquals(1, c.play(329.0, 1.4, clock))
        assertTrue(c.isCredited)
        // Once only.
        assertEquals(0, c.play(331.0, 60.0, clock))
    }

    @Test fun seeksDoNotAdd() {
        val c = PlayCountCredit(30.0)
        val clock = doubleArrayOf(0.0)
        c.play(0.0, 10.0, clock)
        c.noteSeek()
        clock[0] += 0.2
        assertFalse(c.onTime(600.0, true, clock[0])) // seek target: re-anchors, adds nothing
        assertEquals(10.0, c.watchedSeconds, 1e-6)
        // A jump the host did not report (> 2 s per tick) is not counted either.
        clock[0] += 0.2
        assertFalse(c.onTime(615.0, true, clock[0]))
        assertEquals(10.0, c.watchedSeconds, 1e-6)
        assertEquals(1, c.play(615.0, 20.2, clock))
    }

    @Test fun pauseStopsAccumulation() {
        val c = PlayCountCredit(30.0)
        val clock = doubleArrayOf(0.0)
        c.play(0.0, 20.0, clock)
        // Paused for a minute; the paused clock ticks never count.
        repeat(300) { clock[0] += 0.2; assertFalse(c.onTime(20.0, false, clock[0])) }
        assertEquals(20.0, c.watchedSeconds, 1e-6)
        assertEquals(0, c.play(20.0, 9.8, clock))
        assertEquals(1, c.play(29.8, 0.4, clock))
    }

    @Test fun fastForwardCountsWallClockOnly() {
        val c = PlayCountCredit(30.0)
        val clock = doubleArrayOf(0.0)
        assertEquals(0, c.play(0.0, 20.0, clock, rate = 2.0)) // 40 s of content in 20 s
        assertEquals(20.0, c.watchedSeconds, 1e-6)
    }

    @Test fun zeroThresholdCreditsOnStart() {
        val c = PlayCountCredit(0.0)
        assertTrue(c.onStart())
        assertFalse(c.onStart())
        assertFalse(c.onTime(300.0, true, 0.0))
    }

    @Test fun nonZeroThresholdDoesNotCreditOnStart() {
        val c = PlayCountCredit(1.0)
        assertFalse(c.onStart())
        assertFalse(c.onTime(300.0, true, 0.0))
    }

    @Test fun resetStartsOver() {
        val c = PlayCountCredit(5.0)
        val clock = doubleArrayOf(0.0)
        assertEquals(1, c.play(0.0, 6.0, clock))
        c.reset()
        assertFalse(c.isCredited)
        assertEquals(0.0, c.watchedSeconds, 1e-9)
        assertEquals(1, c.play(100.0, 5.2, clock))
    }
}
