package de.letzgo.stashy.ui

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import de.letzgo.stashy.data.Page
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.data.SceneEvent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.launch

/**
 * Infinite-scroll list state (iOS pattern: `currentPage`, `hasMorePages`, `isLoadingMore`).
 * `loader(page)` gets 1-based pages, like Stash's `FindFilterType.page`.
 */
class PagedList<T>(
    private val scope: CoroutineScope,
    val pageSize: Int = 40,
    private val loader: suspend (page: Int, perPage: Int) -> Page<T>,
) {
    val items = mutableStateListOf<T>()
    var totalCount by mutableStateOf(0); private set
    var isLoading by mutableStateOf(false); private set
    var error by mutableStateOf<String?>(null); private set
    var loadedOnce by mutableStateOf(false); private set
    private var page = 0
    /** The last (re)load failed: [items] may belong to an older query, so paging starts over. */
    private var needsReset = false
    private var job: Job? = null
    private var current = 0

    val hasMore: Boolean get() = !loadedOnce || items.size < totalCount

    fun refresh() {
        current++ // the load cancelled here may end at once and must not count as loaded
        job?.cancel()
        isLoading = false
        load(reset = true)
    }

    fun loadMore() {
        if (isLoading || !hasMore) return
        load(reset = needsReset)
    }

    /** "Retry" after [error]: repeats what failed, the whole list or only the next page. */
    fun retry() {
        if (isLoading) return
        if (needsReset || items.isEmpty()) refresh() else load(reset = false)
    }

    /**
     * Patches loaded items in place (live updates); [transform] returns null to drop an item,
     * which also lowers [totalCount].
     */
    fun patch(transform: (T) -> T?) {
        var removed = 0
        for (i in items.indices.reversed()) {
            val old = items[i]
            val new = transform(old)
            when {
                new == null -> { items.removeAt(i); removed++ }
                new != old -> items[i] = new
            }
        }
        if (removed > 0) totalCount = maxOf(0, totalCount - removed)
    }

    /** Call from the list when item [index] becomes visible. */
    fun onItemShown(index: Int) { if (index >= items.size - 8) loadMore() }

    private fun load(reset: Boolean) {
        isLoading = true
        error = null
        val next = if (reset) 1 else page + 1
        if (reset) needsReset = true
        val run = ++current
        job = scope.launch {
            try {
                val result = loader(next, pageSize)
                if (reset) items.clear()
                items.addAll(result.items)
                totalCount = result.count
                page = next
                needsReset = false
            } catch (e: kotlinx.coroutines.CancellationException) {
                throw e
            } catch (e: Exception) {
                error = e.message ?: tr(R.string.unknown_error)
            } finally {
                // A cancelled load must not end the state of the one that replaced it.
                if (run == current) {
                    loadedOnce = true
                    isLoading = false
                }
            }
        }
    }
}

/** iOS `sceneLiveUpdates(using:)` for one scene list. */
fun PagedList<Scene>.applySceneEvent(event: SceneEvent) = patch { event.applyTo(it) }
