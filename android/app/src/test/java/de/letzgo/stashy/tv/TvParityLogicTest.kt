package de.letzgo.stashy.tv

import de.letzgo.stashy.data.HomeRowConfig
import de.letzgo.stashy.data.HomeRowType
import de.letzgo.stashy.data.tools.SimilarScenesScoring
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** Similar Scenes, speed, Home rows, slideshow, RateMe and Match on the TV (`TvLogic.kt`). */
class TvParityLogicTest {
    // MARK: player

    @Test fun speedAndSignedLabels() {
        assertEquals(listOf("0.5×", "0.75×", "1×", "1.25×", "2×"), listOf(0.5f, 0.75f, 1f, 1.25f, 2f).map(TvFormat::speed))
        assertEquals(listOf("+3", "0", "-2"), listOf(3, 0, -2).map(TvFormat::signed))
    }

    @Test fun upNextSkipsPlayedAndUnplayable() {
        val list = listOf("a", "b", "c")
        assertEquals("c", TvUpNext.pick(list, setOf("a"), { it }, { it != "b" }))
        assertNull(TvUpNext.pick(list, list.toSet(), { it }, { true }))
    }

    @Test fun similarScenesAskOnlyForWhatTheSceneHas() {
        assertEquals(listOf("performers", "tags", "studios"), SimilarScenesScoring.candidateFilters(listOf("1"), listOf("2"), "3").map { it.keys.single() })
        assertEquals(listOf("studios"), SimilarScenesScoring.candidateFilters(emptyList(), emptyList(), "3").map { it.keys.single() })
        assertTrue(SimilarScenesScoring.candidateFilters(emptyList(), emptyList(), null).isEmpty())
    }

    // MARK: Home rows

    private fun row(type: HomeRowType, order: Int) = HomeRowConfig(id = type.name, title = "t", isEnabled = true, sortOrder = order, type = type)

    private fun rows(vararg types: HomeRowType) = types.mapIndexed { i, t -> row(t, i) }

    private fun List<HomeRowConfig>.moved(move: Pair<Int, Int>?): List<HomeRowType> {
        val list = toMutableList()
        move?.let { (from, to) -> list.add(to, list.removeAt(from)) }
        return list.map { it.type }
    }

    @Test fun homeRowsStepOverRowsTheTvDoesNotShow() {
        val all = rows(HomeRowType.LastPlayed, HomeRowType.Statistics, HomeRowType.Channels, HomeRowType.Random)
        assertEquals(
            listOf(HomeRowType.Statistics, HomeRowType.Channels, HomeRowType.LastPlayed, HomeRowType.Random),
            all.moved(TvHomeRows.move(all, "LastPlayed", 1)),
        )
        assertEquals(
            listOf(HomeRowType.Channels, HomeRowType.LastPlayed, HomeRowType.Statistics, HomeRowType.Random),
            all.moved(TvHomeRows.move(all, "Channels", -1)),
        )
        assertEquals(
            listOf(HomeRowType.Random, HomeRowType.LastPlayed, HomeRowType.Statistics, HomeRowType.Channels),
            all.moved(TvHomeRows.moveToTop(all, "Random")),
        )
    }

    @Test fun homeRowsStopAtTheEnds() {
        // Statistics is first in the store but hidden: Channels is the top row on the TV.
        val all = rows(HomeRowType.Statistics, HomeRowType.Channels, HomeRowType.Random)
        assertFalse(TvHomeRows.canMove(all, "Channels", -1))
        assertFalse(TvHomeRows.canMove(all, "Random", 1))
        assertFalse(TvHomeRows.canMove(all, "Statistics", 1))
        assertNull(TvHomeRows.move(all, "Channels", -1))
        assertNull(TvHomeRows.moveToTop(all, "Channels"))
    }

    // MARK: slideshow

    @Test fun slideshowIntervalCycles() {
        assertEquals(5, TvSlideshow.interval(0))
        assertEquals(listOf(5, 10, 3), listOf(3, 5, 10).map(TvSlideshow::nextInterval))
        assertEquals(10, TvSlideshow.nextInterval(7))
    }

    @Test fun slideshowWrapsOnlyOnceTheListIsComplete() {
        assertEquals(1, TvSlideshow.step(0, 3, 1, hasMore = true))
        assertNull(TvSlideshow.step(2, 3, 1, hasMore = true))
        assertNull(TvSlideshow.step(0, 3, -1, hasMore = true))
        assertEquals(0, TvSlideshow.step(2, 3, 1, hasMore = false))
        assertEquals(2, TvSlideshow.step(0, 3, -1, hasMore = false))
        assertNull(TvSlideshow.step(0, 1, 1, hasMore = false))
        assertTrue(TvSlideshow.needsMore(7, 10, hasMore = true))
        assertFalse(TvSlideshow.needsMore(6, 10, hasMore = true))
        assertFalse(TvSlideshow.needsMore(9, 10, hasMore = false))
    }

    // MARK: RateMe, Match

    @Test fun rateMeStarsPreviewTheFocusUntilARatingIsWritten() {
        fun filled(draft: Int?, focused: Int?) = (1..5).count { TvRateMe.isStarFilled(it, draft, focused) }
        assertEquals(0, filled(null, null))
        assertEquals(3, filled(null, 3))
        assertEquals(4, filled(80, 2))
    }

    private fun stage(
        isBattle: Boolean = true, hasVictor: Boolean = false, needsStarter: Boolean = false, hasStarters: Boolean = false,
        bracketFinished: Boolean = false, bracketSaved: Boolean = false, hasPair: Boolean = false, isLoading: Boolean = false,
    ) = TvMatchStage.of(isBattle, hasVictor, needsStarter, hasStarters, bracketFinished, bracketSaved, hasPair, isLoading)

    @Test fun matchStages() {
        assertEquals(TvMatchStage.Other, stage(isBattle = false, hasPair = true))
        assertEquals(TvMatchStage.Loading, stage(isLoading = true))
        assertEquals(TvMatchStage.Other, stage())
        // The next pair loads while the old one stays: the focus must not move.
        assertEquals(TvMatchStage.Duel, stage(hasPair = true, isLoading = true))
        assertEquals(TvMatchStage.Loading, stage(needsStarter = true, isLoading = true))
        assertEquals(TvMatchStage.Starters, stage(needsStarter = true, hasStarters = true))
        assertEquals(TvMatchStage.Loading, stage(bracketFinished = true, isLoading = true))
        assertEquals(TvMatchStage.SaveFailed, stage(bracketFinished = true))
        assertEquals(TvMatchStage.Saved, stage(bracketFinished = true, bracketSaved = true))
        assertEquals(TvMatchStage.Victory, stage(hasVictor = true, hasPair = true))
    }

    // MARK: sidebar

    @Test fun markersIsALibraryEntryAndDiscoverIsFixed() {
        assertTrue(TvRootTab.Markers.isLibrary)
        assertTrue(TvRootTab.Discover in TvRootTab.fixed)
        assertFalse(TvRootTab.Discover.isLibrary)
    }
}
