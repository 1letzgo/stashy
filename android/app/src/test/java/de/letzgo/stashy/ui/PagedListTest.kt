package de.letzgo.stashy.ui

import de.letzgo.stashy.data.Page
import de.letzgo.stashy.ui.search.SearchFailure
import de.letzgo.stashy.ui.tools.downloads.inSentence
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.util.Locale

/** Failures of a paged list: what stays on screen and what "Retry" repeats. */
class PagedListTest {
    private val scope = CoroutineScope(Dispatchers.Unconfined)
    private val asked = mutableListOf<Int>()
    private var fails = false

    /** Five items, two per page. */
    private val list = PagedList(scope, pageSize = 2) { page, per ->
        asked += page
        if (fails) error("offline")
        Page(5, (1..5).drop((page - 1) * per).take(per))
    }

    @Test
    fun firstLoadFailureIsAnErrorAndRetries() {
        fails = true
        list.refresh()
        assertNotNull(list.error)
        assertTrue(list.items.isEmpty() && list.loadedOnce && !list.isLoading)
        fails = false
        list.retry()
        assertNull(list.error)
        assertEquals(listOf(1, 2), list.items.toList())
    }

    @Test
    fun failedPageKeepsItemsAndRepeatsOnlyThatPage() {
        list.refresh()
        fails = true
        list.loadMore()
        assertEquals(listOf(1, 2), list.items.toList())
        assertNotNull(list.error)
        fails = false
        list.retry()
        assertEquals(listOf(1, 2, 3, 4), list.items.toList())
        assertEquals(listOf(1, 2, 2), asked)
    }

    @Test
    fun failedReloadNeverAppendsPageOneToTheOldItems() {
        list.refresh()
        list.loadMore()
        fails = true
        list.refresh()
        assertEquals(listOf(1, 2, 3, 4), list.items.toList())
        fails = false
        list.loadMore()
        assertEquals(listOf(1, 2), list.items.toList())
        list.loadMore()
        assertEquals(listOf(1, 2, 3, 4), list.items.toList())
    }

    @Test
    fun cancelledLoadDoesNotEndTheNextOne() {
        val gates = mutableListOf<CompletableDeferred<Unit>>()
        val slow = PagedList(scope, pageSize = 2) { _, _ ->
            CompletableDeferred<Unit>().also { gates += it }.await()
            Page(1, listOf(gates.size))
        }
        slow.refresh()
        slow.refresh()
        assertTrue(slow.isLoading)
        assertFalse(slow.loadedOnce)
        gates.last().complete(Unit)
        assertEquals(listOf(2), slow.items.toList())
        assertFalse(slow.isLoading)
    }

    @Test
    fun searchFailureTellsNoneSomeAndAllApart() {
        assertEquals(SearchFailure.None, SearchFailure.of(0, 8))
        assertEquals(SearchFailure.Some, SearchFailure.of(3, 8))
        assertEquals(SearchFailure.All, SearchFailure.of(8, 8))
    }

    @Test
    fun titlesInSentencesKeepGermanCapitals() {
        assertEquals("images", "Images".inSentence(Locale.ENGLISH))
        assertEquals("Bilder", "Bilder".inSentence(Locale.GERMAN))
    }
}
