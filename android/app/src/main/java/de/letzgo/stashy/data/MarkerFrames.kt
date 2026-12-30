package de.letzgo.stashy.data

import android.graphics.Bitmap
import coil3.annotation.ExperimentalCoilApi
import coil3.asImage
import coil3.decode.DataSource
import coil3.intercept.Interceptor
import coil3.network.CacheStrategy
import coil3.network.NetworkRequest
import coil3.network.NetworkResponse
import coil3.request.Options
import coil3.request.SuccessResult
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.Request

/**
 * The captured video frames of markers just created. Stash has no upload for a marker image: until
 * its generate job ran, the screenshot URL answers with a "pending" picture. While a marker has a
 * frame here, every image request for its screenshot gets the frame and never reaches the server,
 * so the placeholder is neither shown nor cached (iOS: `seedMarkerThumbnailCache`).
 */
object MarkerFrames {
    /** Thumbnail-sized frames (about 1 MB each); the oldest goes first. */
    internal const val LIMIT = 20

    private val route = Regex("/scene_?marker/([^/?#]+)/screenshot/?(?:[?#]|$)")
    private val store = FrameStore<Bitmap>(LIMIT)

    /** Marker id of a screenshot address (old and new route form); null for every other address. */
    fun markerId(url: String): String? = route.find(url)?.groupValues?.get(1)

    fun put(serverId: String?, markerId: String, frame: Bitmap) = store.put(serverId, markerId, frame)
    fun remove(serverId: String?, markerId: String) = store.remove(serverId, markerId)

    /** Coil interceptor, ahead of the cache keys: answers with the frame while there is one. */
    val interceptor = Interceptor { chain ->
        val frame = markerId(chain.request.data.toString())?.let { store.get(ServerConfigManager.activeConfig?.id, it) }
        if (frame == null) chain.proceed()
        else SuccessResult(frame.asImage(), chain.request, DataSource.MEMORY)
    }

    /**
     * True when an answer to a screenshot URL is the generated still: Stash writes stills as JPEG
     * and sends its placeholder as PNG, both with status 200.
     */
    fun isStill(code: Int, contentType: String?): Boolean {
        val type = contentType?.substringBefore(';')?.trim()?.lowercase() ?: return false
        return code == 200 && type.startsWith("image/") && type != "image/png"
    }

    /**
     * Never takes Stash's placeholder from the disk cache: its address stays the same once the
     * still exists, so a placeholder seen once (a marker added in the browser, the app closed
     * before the job was done) would stay for good. Everything else is cached as before.
     */
    @OptIn(ExperimentalCoilApi::class)
    val cacheStrategy = object : CacheStrategy by CacheStrategy.DEFAULT {
        override suspend fun read(cacheResponse: NetworkResponse, networkRequest: NetworkRequest, options: Options): CacheStrategy.ReadResult =
            if (isPlaceholder(networkRequest.url, cacheResponse.headers["Content-Type"])) CacheStrategy.ReadResult(networkRequest)
            else CacheStrategy.DEFAULT.read(cacheResponse, networkRequest, options)
    }

    /** True for a marker screenshot address that answered with Stash's PNG placeholder. */
    fun isPlaceholder(url: String, contentType: String?): Boolean =
        markerId(url) != null && contentType?.substringBefore(';')?.trim().equals("image/png", ignoreCase = true)

    /** Asks Stash (past every image cache) whether [marker]'s still exists by now. */
    suspend fun stillExists(marker: SceneMarker): Boolean = withContext(Dispatchers.IO) {
        val url = Net.signed(marker.screenshot) ?: return@withContext false
        runCatching {
            Net.imageClient.newCall(Request.Builder().url(url).build()).execute().use { isStill(it.code, it.header("Content-Type")) }
        }.getOrDefault(false)
    }

    /** Pause before the next look at the server: quick at first, then every half minute. */
    fun retryDelayMs(attempt: Int): Long = (1_000L shl attempt.coerceIn(0, 5)).coerceAtMost(30_000L)
}

/** A small per-server store by marker id, dropping the oldest entry past [limit]. */
internal class FrameStore<T : Any>(private val limit: Int) {
    private val frames = LinkedHashMap<Pair<String?, String>, T>()

    @Synchronized fun put(serverId: String?, id: String, frame: T) {
        frames.remove(serverId to id)
        frames[serverId to id] = frame
        while (frames.size > limit) frames.remove(frames.keys.first())
    }

    @Synchronized fun get(serverId: String?, id: String): T? = frames[serverId to id]

    @Synchronized fun remove(serverId: String?, id: String) { frames.remove(serverId to id) }
}
