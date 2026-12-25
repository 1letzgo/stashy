package de.letzgo.stashy.feeds

import de.letzgo.stashy.data.KeyedGate
import de.letzgo.stashy.ui.feeds.PreloadWindow
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.async
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class PicsLoadingTest {
    @Test fun picturesAheadStartBelowTheScreenAndStopAtTheEnd() {
        assertEquals(listOf(2, 3, 4, 5), PreloadWindow.imagesAhead(1, 40).toList())
        assertEquals(listOf(39), PreloadWindow.imagesAhead(38, 40).toList())
        assertTrue(PreloadWindow.imagesAhead(39, 40).isEmpty())
        // The loading row at the end of the list is no post.
        assertTrue(PreloadWindow.imagesAhead(40, 40).isEmpty())
        assertTrue(PreloadWindow.imagesAhead(0, 0).isEmpty())
        // Only the header row is visible.
        assertEquals(listOf(0, 1, 2, 3), PreloadWindow.imagesAhead(-1, 40).toList())
    }

    @Test fun sameKeyWaitsAndOtherKeysDoNot() = runBlocking {
        val gate = KeyedGate()
        val release = CompletableDeferred<Unit>()
        val log = ArrayList<String>()
        val first = async { gate.withKey("a") { log += "a1"; release.await(); log += "a1 done" } }
        val second = async { gate.withKey("a") { log += "a2" } }
        val other = async { gate.withKey("b") { log += "b" } }
        other.await()
        assertEquals(listOf("a1", "b"), log)
        release.complete(Unit)
        first.await(); second.await()
        assertEquals(listOf("a1", "b", "a1 done", "a2"), log)
        assertEquals(0, gate.size)
    }

    @Test fun cancelledCallerLetsTheNextOneIn() = runBlocking {
        val gate = KeyedGate()
        val first = launch { gate.withKey("a") { CompletableDeferred<Unit>().await() } }
        yield()
        val second = async { gate.withKey("a") { "loaded" } }
        yield()
        first.cancelAndJoin()
        assertEquals("loaded", second.await())
        assertEquals(0, gate.size)
    }
}
