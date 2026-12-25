package de.letzgo.stashy.data

import coil3.intercept.Interceptor
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock

/** One caller at a time per key; a key without callers takes no memory. */
class KeyedGate {
    private class Entry { val mutex = Mutex(); var users = 0 }

    private val entries = HashMap<String, Entry>()

    val size: Int get() = synchronized(entries) { entries.size }

    suspend fun <T> withKey(key: String, block: suspend () -> T): T {
        val entry = synchronized(entries) { entries.getOrPut(key) { Entry() }.also { it.users++ } }
        try {
            return entry.mutex.withLock { block() }
        } finally {
            synchronized(entries) { if (--entry.users == 0) entries.remove(key) }
        }
    }
}

/**
 * Coil starts one download per request, also for a URL that is already on its way: a prefetched
 * image that scrolls into view, or one performer's portrait on several posts, went over the
 * network again each time. The second request now waits and takes the first one's cached file.
 * Runs behind [ImageCacheKeys.interceptor], which sets the key.
 */
object ImageRequestGate {
    private val gate = KeyedGate()

    val interceptor = Interceptor { chain ->
        val key = chain.request.diskCacheKey
        if (key == null) chain.proceed() else gate.withKey(key) { chain.proceed() }
    }
}
