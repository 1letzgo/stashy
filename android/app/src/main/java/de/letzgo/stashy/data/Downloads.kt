package de.letzgo.stashy.data

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import android.content.Context
import android.os.Looper
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import de.letzgo.stashy.data.tools.DownloadsEngine
import de.letzgo.stashy.data.tools.DownloadsFetch
import de.letzgo.stashy.data.tools.DownloadsTransfer
import de.letzgo.stashy.data.tools.DownloadsPendingStore
import de.letzgo.stashy.data.tools.DownloadsStore
import de.letzgo.stashy.data.tools.PendingImage
import de.letzgo.stashy.data.tools.PendingImageDownload
import de.letzgo.stashy.data.tools.PendingSceneDownload
import coil3.SingletonImageLoader
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import java.io.File
import kotlinx.serialization.json.Json as KJson

// ---------------------------------------------------------------------------------------------
// Metadata models — same JSON shape as iOS (`downloads_metadata.json`,
// `gallery_downloads_metadata.json`), so field names must not change.
// ---------------------------------------------------------------------------------------------

/**
 * iOS: `DownloadedScene` (StashDBViewModel.swift). Paths are relative to [Downloads.root]
 * (`"<sceneId>/video.mp4"`, `"<sceneId>/thumbnail.jpg"`) exactly like iOS writes them.
 * [downloadDate] is Swift's default `JSONEncoder` date: seconds since 2001-01-01 UTC ([AppleDate]).
 */
@Serializable
data class DownloadedScene(
    val id: String,
    val title: String? = null,
    val details: String? = null,
    val date: String? = null,
    val studioName: String? = null,
    val performerNames: List<String> = emptyList(),
    val downloadDate: Double = 0.0,
    val localVideoPath: String = "",
    val localThumbnailPath: String = "",
    val duration: Double? = null,
    /** Where offline playback stopped (seconds); null once watched to the end. */
    val resumeTime: Double? = null,
    /** Stasharr: the scene is only this stretch of the downloaded file. */
    val part: ScenePart? = null,
) {
    val downloadDateMillis: Long get() = AppleDate.toEpochMillis(downloadDate)

    /** A [Scene] built from the metadata, for pushing the scene detail offline. */
    fun toScene(): Scene = Scene(
        id = id,
        title = title,
        details = details,
        date = date,
        duration = duration,
        resumeTime = resumeTime,
        part = part,
        studio = studioName?.let { Studio(id = "", name = it) },
        performers = performerNames.map { Performer(id = "", name = it) },
    )
}

/** iOS: `DownloadedGallery` — a downloaded gallery, tag image set, filter set or single image. */
@Serializable
data class DownloadedGallery(
    val id: String,
    val title: String? = null,
    val studioName: String? = null,
    val performerNames: List<String> = emptyList(),
    val downloadDate: Double = 0.0,
    val localCoverPath: String? = null,
    val images: List<DownloadedGalleryImage> = emptyList(),
    val isSingleImage: Boolean = false,
    /** "gallery" | "image" | "tag"; optional like iOS. */
    val sourceKind: String? = null,
    /** Server image count at download time ("50 of 400"). */
    val serverImageCount: Int? = null,
) {
    /** iOS: `DownloadedGallery.Kind`. */
    enum class Kind(val raw: String) { Gallery("gallery"), Image("image"), Tag("tag") }

    val resolvedKind: Kind get() =
        Kind.entries.firstOrNull { it.raw == sourceKind } ?: if (isSingleImage) Kind.Image else Kind.Gallery

    val displayTitle: String get() {
        val trimmed = title?.trim().orEmpty()
        if (trimmed.isNotEmpty()) return trimmed
        return when (resolvedKind) {
            Kind.Image -> tr(R.string.untitled_image)
            Kind.Tag -> tr(R.string.untitled_tag)
            Kind.Gallery -> tr(R.string.untitled_gallery)
        }
    }

    val mayHaveMore: Boolean get() = serverImageCount?.let { it > images.size } ?: false
    val downloadDateMillis: Long get() = AppleDate.toEpochMillis(downloadDate)
}

/** iOS: `DownloadedGalleryImage`. */
@Serializable
data class DownloadedGalleryImage(
    val id: String,
    val localPath: String,
    val title: String? = null,
    val createdAt: String? = null,
    val isVideo: Boolean = false,
    val thumbnailPath: String? = null,
    val performerNames: List<String>? = null,
    val tagNames: List<String>? = null,
)

/** iOS: `ActiveDownload` — progress of one transfer (scene bytes or image units). */
data class ActiveDownload(
    val id: String,
    val title: String,
    val progress: Double,
    val totalSize: Long = 0,
    val downloadedSize: Long = 0,
    /** Bytes per second; 0 until the first sample. */
    val speed: Double = 0.0,
    /** Image downloads count files: "7 of 50 images". */
    val completedUnits: Int = 0,
    val totalUnits: Int = 0,
)

/** Swift `Date` ↔ Double seconds since the reference date 2001-01-01T00:00:00Z. */
object AppleDate {
    /** Seconds between 1970-01-01 and 2001-01-01. */
    const val REFERENCE_OFFSET_SECONDS = 978_307_200.0

    fun fromEpochMillis(millis: Long): Double = millis / 1000.0 - REFERENCE_OFFSET_SECONDS
    fun toEpochMillis(reference: Double): Long = ((reference + REFERENCE_OFFSET_SECONDS) * 1000.0).toLong()
    fun now(): Double = fromEpochMillis(System.currentTimeMillis())
}

/**
 * Encoder/decoder for the two metadata files. Pure Kotlin (unit-tested). Defaults are encoded
 * (iOS needs `performerNames`, `isSingleImage` … present); nil optionals are omitted like
 * Swift's synthesized `encodeIfPresent`.
 */
object DownloadsMetadataCodec {
    val json = KJson {
        ignoreUnknownKeys = true
        encodeDefaults = true
        explicitNulls = false
        coerceInputValues = true
        isLenient = true
    }
    private val scenes = ListSerializer(DownloadedScene.serializer())
    private val galleries = ListSerializer(DownloadedGallery.serializer())

    fun encodeScenes(list: List<DownloadedScene>): String = json.encodeToString(scenes, list)
    fun decodeScenes(text: String): List<DownloadedScene> = json.decodeFromString(scenes, text)
    fun encodeGalleries(list: List<DownloadedGallery>): String = json.encodeToString(galleries, list)
    fun decodeGalleries(text: String): List<DownloadedGallery> = json.decodeFromString(galleries, text)

    /** iOS: `updateLocalResumeTime` rule — ≤ 1 s or ≥ 98 % clears the position. */
    fun resolvedResumeTime(seconds: Double, duration: Double?): Double? {
        var resume: Double? = if (seconds > 1) seconds else null
        if (duration != null && duration > 0 && (100.0 / duration) * seconds >= 98) resume = null
        return resume
    }

    /** iOS: `Scene.downloadFileExtension` — file format, else the stream path's extension, else mp4. */
    fun sceneFileExtension(format: String?, streamPath: String?): String {
        format?.lowercase()?.filter { it.isLetterOrDigit() }?.take(5)?.takeIf { it.isNotEmpty() }?.let { return it }
        streamPath?.substringBefore('?')?.let { clean ->
            val last = clean.substringAfterLast('/')
            if (last.contains('.')) {
                last.substringAfterLast('.').lowercase().filter { it.isLetterOrDigit() }.take(5).takeIf { it.isNotEmpty() }?.let { return it }
            }
        }
        return "mp4"
    }

    /** iOS: `StashImage.fileExtension` (lowercased, "jpg" fallback as the downloader uses it). */
    fun imageFileExtension(basename: String?, path: String?, imagePath: String?): String {
        fun ext(name: String?): String? {
            val last = name?.substringBefore('?')?.substringAfterLast('/') ?: return null
            if (!last.contains('.')) return null
            return last.substringAfterLast('.').takeIf { it.isNotEmpty() }
        }
        return (ext(basename) ?: ext(path) ?: ext(imagePath))?.lowercase() ?: "jpg"
    }

    /**
     * Title stored for a downloaded image: the trimmed server title, else the file name without
     * its extension (Stash's own UI falls back to the file name too). iOS: `StashImage.downloadTitle`.
     */
    fun imageTitle(title: String?, basename: String?, path: String?): String? {
        title?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        val name = basename?.trim()?.takeIf { it.isNotEmpty() }
            ?: path?.substringBefore('?')?.trimEnd('/', '\\')?.substringAfterLast('/')?.substringAfterLast('\\')?.trim()?.takeIf { it.isNotEmpty() }
            ?: return null
        val dot = name.lastIndexOf('.')
        return if (dot > 0) name.substring(0, dot) else name
    }
}

/** Adds fetched images to the gallery list, per job mode. Pure (unit-tested). */
internal object DownloadsImageCommit {
    fun merge(list: List<DownloadedGallery>, p: PendingImageDownload, stored: List<DownloadedGalleryImage>, now: Double): List<DownloadedGallery> {
        if (stored.isEmpty()) return list
        val existing = list.firstOrNull { it.id == p.entryId }
        val fresh = stored.map { it.id }.toSet()
        // A server with failed images left counts them, so the entry shows "47 of 50" and offers Sync.
        val count = p.serverImageCount?.let { maxOf(it, p.images.size) }
        fun prepended(entry: DownloadedGallery) =
            entry.copy(images = stored + entry.images.filter { it.id !in fresh }, downloadDate = now, serverImageCount = count)
        return when (p.mode) {
            PendingImageDownload.MODE_SYNC -> list.map { if (it.id == p.entryId) prepended(it) else it }
            PendingImageDownload.MODE_FILTER ->
                if (existing != null) list.map { if (it.id == p.entryId) prepended(it) else it }
                else listOf(DownloadedGallery(
                    id = p.entryId, title = p.entryTitle, downloadDate = now, localCoverPath = stored.first().localPath,
                    images = stored, isSingleImage = false, sourceKind = p.sourceKind, serverImageCount = count,
                )) + list
            else -> list.filter { it.id != p.entryId } + DownloadedGallery(
                id = p.entryId, title = p.entryTitle, studioName = p.studioName, performerNames = p.performerNames,
                downloadDate = now, localCoverPath = stored.first().thumbnailPath ?: stored.first().localPath,
                images = stored, isSingleImage = p.mode == PendingImageDownload.MODE_IMAGE, sourceKind = p.sourceKind, serverImageCount = count,
            )
        }
    }
}

/**
 * iOS: `DownloadManager` (+ `LocalDownloadStore`). Offline scenes and image sets under
 * `filesDir/Downloads/<serverId>/` with the iOS layout: `<sceneId>/thumbnail.jpg`, `<sceneId>/video.<ext>`,
 * `gallery-<entryId>/<imageId>.<ext>` (+ `<imageId>_thumb.jpg`), metadata JSON next to them.
 * Transfers run in a WorkManager foreground worker ([DownloadsEngine]); all state below is
 * Compose state, mutated on the main thread only. It always shows the active server; transfers of
 * another server keep running after a switch and are written to that server's files (iOS cancels them).
 */
object Downloads {
    const val METADATA_FILE = "downloads_metadata.json"
    const val GALLERY_METADATA_FILE = "gallery_downloads_metadata.json"
    /** iOS: `maxParallelSceneDownloads`. */
    const val MAX_PARALLEL_SCENE_DOWNLOADS = 2
    /** iOS: `TabManager.downloadBatchSizeOptions`. */
    val batchSizeOptions = listOf(5, 10, 25, 50, 100, 200)

    /** iOS: `downloadsRoot` — one folder per server below it. */
    val base: File get() = File(Prefs.appContext.filesDir, "Downloads")
    /** iOS: `downloadsFolder` of the active server. */
    val root: File get() = folderFor(storeKey)
    fun folderFor(serverKey: String) = File(base, serverKey)
    /** iOS: `storeServerKey`. */
    @Volatile var storeKey: String = DownloadsStore.NO_SERVER
        private set

    var downloads by mutableStateOf<List<DownloadedScene>>(emptyList())
        private set
    var galleryDownloads by mutableStateOf<List<DownloadedGallery>>(emptyList())
        private set
    /** id → transfer (scenes, galleries `<id>`, `image-<id>`, `tag-<id>`, `filter-<id>`). */
    var activeDownloads by mutableStateOf<Map<String, ActiveDownload>>(emptyMap())
        private set
    /** Scene ids waiting for one of the [MAX_PARALLEL_SCENE_DOWNLOADS] slots. */
    var queuedSceneIds by mutableStateOf<Set<String>>(emptySet())
        private set

    /** Thread-safe mirror of the downloaded scene ids (read by `Scene.thumbnailURL` / `streamURL`). */
    @Volatile var downloadedSceneIDs: Set<String> = emptySet()
        private set
    @Volatile private var videoPaths: Map<String, String> = emptyMap()

    @Volatile private var loaded = false
    /** Lazy so plain JVM unit tests that touch `Scene.thumbnailURL` never resolve `Dispatchers.Main`. */
    private val scope by lazy { CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate) }
    @OptIn(ExperimentalCoroutinesApi::class)
    private val writer by lazy { Dispatchers.IO.limitedParallelism(1) }

    /** Waiting scenes of every server, ready to run whichever one is active then. */
    private val sceneQueue = ArrayDeque<PendingSceneDownload>()
    /** Job keys ([DownloadsPendingStore.sceneKey]) of the transferring scenes, of every server. */
    private val runningSceneKeys = mutableSetOf<String>()
    private fun sceneKey(id: String) = DownloadsPendingStore.sceneKey(storeKey, id)
    /**
     * One token per started image entry. A fetch whose token is gone (cancelled) or replaced
     * (cancelled and started again) drops its result — iOS: `cancelledEntries`.
     */
    private val entryTokens = mutableMapOf<String, Long>()
    private var tokenCounter = 0L
    private val speedSamples = mutableMapOf<String, Pair<Long, Long>>()

    /** iOS: `galleryNewestBatchSize` (Settings › Downloads, `download_batch_size`). */
    val galleryNewestBatchSize: Int get() =
        Prefs.int("download_batch_size", 50).takeIf { it in batchSizeOptions } ?: 50
    /** iOS: `sceneNewestBatchSize` (`scene_download_batch_size`). */
    val sceneNewestBatchSize: Int get() =
        Prefs.int("scene_download_batch_size", 5).takeIf { it in batchSizeOptions } ?: 5

    // MARK: - Startup

    /** Loads the metadata (cheap, synchronous) and restores in-flight workers. Call from `Application.onCreate`. */
    fun init(context: Context) {
        if (loaded) return
        synchronized(this) {
            if (loaded) return
            openStore(context.applicationContext)
            loaded = true
            // A cover changed in the app: renew the offline copy (one collector for every screen).
            scope.launch {
                SceneEvents.events.collect { event ->
                    if (event is SceneEvent.CoverUpdated) refreshThumbnail(event.sceneId, event.updatedAt)
                }
            }
        }
    }

    private fun ensureLoaded() { if (!loaded) runCatching { init(Prefs.appContext) } }

    /** iOS: `switchStoreIfNeeded` — another server became active: its own downloads replace the list. */
    internal fun serverChanged() {
        if (!loaded) return
        onMain {
            if (DownloadsStore.serverKey(ServerConfigManager.activeConfig?.id) != storeKey) openStore(Prefs.appContext)
        }
    }

    /** Transfers of a deleted server stop; its finished downloads stay until it is added again. */
    internal fun serverDeleted(config: ServerConfig) {
        if (!loaded) return
        val key = DownloadsStore.serverKey(config.id)
        onMain {
            sceneQueue.removeAll { it.serverKey == key }
            runningSceneKeys.removeAll { it.startsWith(key + "__") }
            scope.launch(Dispatchers.IO) {
                val app = Prefs.appContext
                DownloadsPendingStore.keys(app).filter { DownloadsPendingStore.serverKeyForKey(it) == key }.forEach { DownloadsEngine.cancel(app, it) }
            }
            startNextQueuedScenesIfPossible()
        }
    }

    /** iOS: `openStore` — folder, migration, metadata, then the running jobs of this server. */
    private fun openStore(app: Context) {
        val config = ServerConfigManager.activeConfig
        val key = DownloadsStore.serverKey(config?.id)
        val base = File(app.filesDir, "Downloads").apply { mkdirs() }
        if (config != null) {
            val address = "${config.serverAddress}:${config.port.orEmpty()}${config.subpath.orEmpty()}"
            DownloadsStore.migrateLegacy(base, key)
            DownloadsStore.adoptOrphan(base, key, address, ServerConfigManager.savedServers.map { DownloadsStore.serverKey(it.id) }.toSet())
            File(base, key).mkdirs()
            DownloadsStore.rememberAddress(File(base, key), address)
        }
        val dir = File(base, key).apply { mkdirs() }
        storeKey = key
        entryTokens.clear()
        speedSamples.clear()
        thumbnailVersions.clear()
        titleBackfillDone = false

        val galleries = DownloadsStore.readGalleries(dir)
        val scenes = DownloadsStore.readScenes(dir)
        galleryDownloads = galleries.orEmpty()
        setScenes(scenes.orEmpty())
        val waiting = sceneQueue.filter { it.serverKey == key }
        queuedSceneIds = waiting.map { it.sceneId }.toSet()
        activeDownloads = waiting.associate { it.sceneId to ActiveDownload(it.sceneId, it.title, 0.0) }

        scope.launch {
            val pending = withContext(Dispatchers.IO) { DownloadsEngine.restore(app) }
            pending.forEach { job ->
                if (job.isScene) runningSceneKeys += job.key
                if (job.serverKey == storeKey && activeDownloads[job.id] == null && !isFinished(job)) {
                    activeDownloads = activeDownloads + (job.id to ActiveDownload(job.id, job.title, 0.02))
                }
            }
            if (storeKey != key) return@launch
            val protected = withContext(Dispatchers.IO) { DownloadsPendingStore.protectedFolders(app, key) }
            if (scenes !is DownloadsStore.Read.Ok || scenes.fromBackup) {
                // The list is damaged or older than the files: finished videos come back by their id.
                val known = downloads.map { it.id }.toSet()
                val found = withContext(Dispatchers.IO) { DownloadsStore.recoverScenes(dir, known, protected, AppleDate.now()) }
                    .filter { it.id !in downloadedSceneIDs }
                if (storeKey == key && found.isNotEmpty()) { setScenes(downloads + found); saveMetadata() }
            } else {
                withContext(Dispatchers.IO) { DownloadsStore.cleanup(dir, scenes, galleries, protected) }
            }
        }
    }

    private fun isFinished(job: de.letzgo.stashy.data.tools.RestoredDownload) = job.isScene && job.id in downloadedSceneIDs

    private fun setScenes(list: List<DownloadedScene>) {
        downloads = list
        downloadedSceneIDs = list.map { it.id }.toSet()
        videoPaths = list.associate { it.id to it.localVideoPath }
    }

    private fun saveMetadata() {
        val snapshot = downloads
        val dir = root
        scope.launch(writer) { DownloadsStore.writeScenes(dir, snapshot) }
    }

    private fun saveGalleryMetadata() {
        val snapshot = galleryDownloads
        val dir = root
        scope.launch(writer) { DownloadsStore.writeGalleries(dir, snapshot) }
    }

    // MARK: - Lookups (any thread)

    fun isDownloaded(id: String): Boolean { ensureLoaded(); return id in downloadedSceneIDs }

    fun localThumbnail(id: String): String? {
        if (!isDownloaded(id)) return null
        val url = File(root, "$id/thumbnail.jpg").takeIf { it.exists() }?.let { "file://${it.absolutePath}" } ?: return null
        // Reading the snapshot map recomposes the list; the `v` item makes Coil load the new file.
        val version = thumbnailVersions[id] ?: return url
        return "$url?v=$version"
    }

    /** Per scene: bumped after the offline cover was replaced, so its model URL (and Coil key) changes. */
    private val thumbnailVersions = mutableStateMapOf<String, Long>()
    private val thumbnailRefreshes = mutableMapOf<String, kotlinx.coroutines.Job>()

    /**
     * The scene's cover changed ([stamp] = its new `updatedAt` bust): fetches it like the first
     * download did (screenshot, width 640, signed) into a temp file and renames it over
     * `thumbnail.jpg`. A failed request keeps the old file. Posts no event, so it cannot loop.
     * Main thread.
     */
    private fun refreshThumbnail(id: String, stamp: String) {
        if (!isDownloaded(id)) return
        val config = ServerConfigManager.activeConfig ?: return
        val url = Net.signed("${config.baseURL}/scene/$id/screenshot?width=640&t=" + android.net.Uri.encode(stamp)) ?: return
        thumbnailRefreshes.remove(id)?.cancel()
        thumbnailRefreshes[id] = scope.launch {
            val target = File(root, "$id/thumbnail.jpg")
            val tmp = File(root, "$id/thumbnail.jpg.new")
            val ok = withContext(Dispatchers.IO) {
                try {
                    DownloadsTransfer.download(url, tmp) { _, _ -> }
                    // rename(2) replaces the target atomically
                    tmp.length() > 0 && tmp.renameTo(target)
                } catch (e: kotlinx.coroutines.CancellationException) {
                    tmp.delete(); throw e
                } catch (e: Exception) {
                    tmp.delete(); false
                }
            }
            if (!ok || ServerConfigManager.activeConfig?.id != config.id || !isDownloaded(id)) return@launch
            // Drop every decoded bitmap of the old file (Coil keys local files by their URL), then new model URL.
            runCatching {
                SingletonImageLoader.get(Prefs.appContext).memoryCache?.let { mem ->
                    mem.keys.filter { it.key.contains("/$id/thumbnail.jpg") }.forEach { mem.remove(it) }
                }
            }
            thumbnailVersions[id] = System.currentTimeMillis()
        }
    }

    fun localVideo(id: String): String? = localVideoFile(id)?.let { "file://${it.absolutePath}" }

    /** iOS: `LocalDownloadStore.videoURL` — metadata path first, then any `video.*` in the folder. */
    fun localVideoFile(id: String): File? {
        if (!isDownloaded(id)) return null
        videoPaths[id]?.takeIf { it.isNotEmpty() }?.let { File(root, it) }?.takeIf { it.exists() }?.let { return it }
        return File(root, id).listFiles()?.firstOrNull { it.nameWithoutExtension == "video" }
    }

    fun localThumbnailFile(scene: DownloadedScene): File = File(root, scene.localThumbnailPath)

    fun downloadedScene(id: String): DownloadedScene? = downloads.firstOrNull { it.id == id }

    /** Stored offline playback position (seconds), for the player's resume. */
    fun resumeTime(sceneId: String): Double? = downloads.firstOrNull { it.id == sceneId }?.resumeTime

    /** Whether the Downloads page has anything to offer: the right to download, or stored items. */
    val isOffered: Boolean get() = ServerAccess.canDownload || downloads.isNotEmpty() || galleryDownloads.isNotEmpty() || activeDownloads.isNotEmpty()

    fun isGalleryDownloaded(id: String) = galleryDownloads.any { it.id == id }
    fun downloadedGallery(id: String): DownloadedGallery? = galleryDownloads.firstOrNull { it.id == id }
    fun localFile(image: DownloadedGalleryImage): File = File(root, image.localPath)
    /** Grid preview, falling back to the full file for entries without one. */
    fun thumbnailFile(image: DownloadedGalleryImage): File =
        image.thumbnailPath?.let { File(root, it) }?.takeIf { it.exists() } ?: localFile(image)
    fun localCoverFile(gallery: DownloadedGallery): File? = gallery.localCoverPath?.let { File(root, it) }

    /** Folder of a gallery-like entry; prefixed so it never collides with a scene id. */
    fun galleryFolderName(id: String) = "gallery-$id"

    // MARK: - Scene downloads

    /** iOS: `downloadScene(_:)` — queued, at most two transfer at once. */
    fun downloadScene(scene: Scene) {
        ensureLoaded()
        onMain {
            val id = scene.id
            if (isDownloaded(id) || activeDownloads[id] != null) return@onMain
            if (!requireDownloadEntitlement()) return@onMain
            val pending = pendingScene(scene) ?: return@onMain
            sceneQueue.addLast(pending)
            queuedSceneIds = queuedSceneIds + id
            activeDownloads = activeDownloads + (id to ActiveDownload(id, pending.title, 0.0))
            startNextQueuedScenesIfPossible()
        }
    }

    private fun startNextQueuedScenesIfPossible() {
        while (runningSceneKeys.size < MAX_PARALLEL_SCENE_DOWNLOADS && sceneQueue.isNotEmpty()) {
            val next = sceneQueue.removeFirst()
            val id = next.sceneId
            runningSceneKeys += DownloadsPendingStore.sceneKey(next.serverKey ?: storeKey, id)
            if (next.serverKey == storeKey) {
                queuedSceneIds = queuedSceneIds - id
                activeDownloads = activeDownloads + (id to ActiveDownload(id, next.title, 0.05))
            }
            DownloadsEngine.enqueueScene(Prefs.appContext, next)
        }
    }

    /** What a worker needs for [scene], bound to the server active now. URLs carry no API key. */
    private fun pendingScene(scene: Scene): PendingSceneDownload? {
        val id = scene.id
        val ext = DownloadsMetadataCodec.sceneFileExtension(scene.files?.firstOrNull()?.format, scene.paths?.stream)
        val videoURL = scene.paths?.stream ?: ServerConfigManager.activeConfig?.let { "${it.baseURL}/scene/$id/stream" } ?: return null
        val meta = DownloadedScene(
            id = id, title = scene.title, details = scene.details, date = scene.date,
            studioName = scene.studio?.name, performerNames = scene.performers.map { it.name },
            downloadDate = 0.0, localVideoPath = "$id/video.$ext", localThumbnailPath = "$id/thumbnail.jpg",
            duration = scene.sceneDuration, part = scene.filePart,
        )
        return PendingSceneDownload(id, scene.title ?: tr(R.string.unknown_scene), videoURL, scene.thumbnailURL, ext, meta, serverKey = storeKey)
    }

    /** A slot came free — finished, failed or cancelled. */
    private fun finishSceneDownload(serverKey: String, id: String) {
        runningSceneKeys -= DownloadsPendingStore.sceneKey(serverKey, id)
        // Jobs started before the per-server split have no server in their key.
        if (serverKey == DownloadsStore.legacyServerKey(base)) runningSceneKeys -= "scene-$id"
        sceneQueue.removeAll { it.sceneId == id && it.serverKey == serverKey }
        if (serverKey == storeKey) {
            speedSamples.remove(id)
            queuedSceneIds = queuedSceneIds - id
        }
        startNextQueuedScenesIfPossible()
    }

    /** iOS: `SceneDownloadScope` — whose scenes a bulk download takes. */
    sealed class SceneDownloadScope {
        data class Performer(val id: String) : SceneDownloadScope()
        data class Studio(val id: String) : SceneDownloadScope()
        data class Tag(val id: String) : SceneDownloadScope()
        data class Group(val id: String) : SceneDownloadScope()
        /** A saved scene filter, already sanitised into a `scene_filter` fragment. */
        data class SavedFilter(val filter: JsonObject) : SceneDownloadScope()

        val sceneFilter: JsonObject get() = when (this) {
            is Performer -> criterion("performers", id, depth = false)
            is Studio -> criterion("studios", id, depth = true, depthValue = StudioCountsStore.contentDepth)
            is Tag -> criterion("tags", id, depth = true, depthValue = TagHierarchyStore.contentDepth)
            is Group -> criterion("groups", id, depth = false)
            is SavedFilter -> filter
        }

        private fun criterion(key: String, id: String, depth: Boolean, depthValue: Int = 0) = buildJsonObject {
            put(key, buildJsonObject {
                put("value", JsonArray(listOf(JsonPrimitive(id))))
                put("modifier", JsonPrimitive("INCLUDES"))
                if (depth) put("depth", JsonPrimitive(depthValue))
            })
        }
    }

    /** iOS: `downloadScenes(for:limit:scopeName:)` — newest first, skips what is already here. */
    fun downloadScenes(scope: SceneDownloadScope, limit: Int?, scopeName: String) {
        ensureLoaded()
        onMain {
            if (!requireDownloadEntitlement()) return@onMain
            val key = storeKey
            this.scope.launch {
                val scenes = fetchOrNotify { DownloadsFetch.scenes(scope.sceneFilter, limit) } ?: return@launch
                if (key != storeKey) return@launch
                val pending = scenes.filter { !isDownloaded(it.id) && activeDownloads[it.id] == null }
                if (pending.isEmpty()) {
                    notify(if (scenes.isEmpty()) tr(R.string.empty_scenes_for_arg, scopeName) else tr(R.string.all_scenes_already_downloaded))
                    return@launch
                }
                notify(tr(R.string.downloading_arg_scene_s_from, pending.size, scopeName))
                pending.forEach { downloadScene(it) }
            }
        }
    }

    // MARK: - Resume (offline playback)

    /** iOS: `updateLocalResumeTime` — past 98 % the position is dropped. */
    fun updateLocalResumeTime(id: String, seconds: Double, duration: Double?) {
        onMain {
            val index = downloads.indexOfFirst { it.id == id }
            if (index < 0) return@onMain
            val resume = DownloadsMetadataCodec.resolvedResumeTime(seconds, duration ?: downloads[index].duration)
            if (downloads[index].resumeTime == resume) return@onMain
            setScenes(downloads.toMutableList().also { it[index] = it[index].copy(resumeTime = resume) })
            saveMetadata()
        }
    }

    /** For the player: remembers where offline playback of [sceneId] stopped. */
    fun saveResumeTime(sceneId: String, seconds: Double, duration: Double? = null) =
        updateLocalResumeTime(sceneId, seconds, duration)

    // MARK: - Delete / cancel

    fun deleteDownload(id: String) {
        onMain {
            if (downloads.none { it.id == id }) return@onMain
            setScenes(downloads.filter { it.id != id })
            saveMetadata()
            val dir = root
            scope.launch(Dispatchers.IO) { File(dir, id).deleteRecursively() }
        }
    }

    fun deleteGalleryDownload(id: String) {
        onMain {
            if (galleryDownloads.none { it.id == id }) return@onMain
            galleryDownloads = galleryDownloads.filter { it.id != id }
            saveGalleryMetadata()
            val dir = root
            scope.launch(Dispatchers.IO) { File(dir, galleryFolderName(id)).deleteRecursively() }
        }
    }

    /** Cancel for whatever the Active / Queued rows show. */
    fun cancelActiveDownload(id: String) {
        onMain {
            if (isRunning(id) || id in queuedSceneIds) cancelDownload(id)
            else cancelGalleryDownload(id)
        }
    }

    private fun isRunning(id: String) = sceneKey(id) in runningSceneKeys || isLegacyRunning(id)
    private fun isLegacyRunning(id: String) = "scene-$id" in runningSceneKeys && storeKey == DownloadsStore.legacyServerKey(base)

    /** Cancels a scene transfer (running or still waiting for a slot) and drops partial data. */
    fun cancelDownload(id: String) {
        onMain {
            if (activeDownloads[id] == null) return@onMain
            if (id in queuedSceneIds && !isRunning(id)) {
                sceneQueue.removeAll { it.sceneId == id && it.serverKey == storeKey }
                queuedSceneIds = queuedSceneIds - id
                activeDownloads = activeDownloads - id
                return@onMain
            }
            if (isLegacyRunning(id)) DownloadsEngine.cancel(Prefs.appContext, "scene-$id")
            else DownloadsEngine.cancel(Prefs.appContext, sceneKey(id))
            activeDownloads = activeDownloads - id
            finishSceneDownload(storeKey, id)
        }
    }

    /** Stops a running gallery / tag / image download and discards what was fetched. */
    fun cancelGalleryDownload(id: String) {
        onMain {
            if (activeDownloads[id] == null) return@onMain
            entryTokens.remove(id)
            DownloadsEngine.cancel(Prefs.appContext, DownloadsPendingStore.entryKey(storeKey, id))
            if (storeKey == DownloadsStore.legacyServerKey(base)) DownloadsEngine.cancel(Prefs.appContext, "entry-$id")
            activeDownloads = activeDownloads - id
            notify(tr(R.string.action_download_cancelled))
        }
    }

    // MARK: - Images, galleries, tags, filters

    /** iOS: `downloadImage(_:)` — one image as its own entry `image-<id>`. */
    fun downloadImage(image: StashImage) {
        ensureLoaded()
        onMain {
            if (!requireDownloadEntitlement()) return@onMain
            val entryId = "image-${image.id}"
            if (isGalleryDownloaded(entryId) || activeDownloads[entryId] != null) return@onMain
            val fileTitle = image.downloadTitle
            val title = fileTitle ?: tr(R.string.image)
            activeDownloads = activeDownloads + (entryId to ActiveDownload(entryId, title, 0.05))
            enqueueImages(
                PendingImageDownload(
                    entryId = entryId, title = title, entryTitle = fileTitle, mode = PendingImageDownload.MODE_IMAGE,
                    images = listOf(pendingImage(image) ?: run { activeDownloads = activeDownloads - entryId; notify(tr(R.string.error_download)); return@onMain }),
                    studioName = image.studio?.name, performerNames = image.performers.orEmpty().mapNotNull { it.name },
                    serverImageCount = 1, sourceKind = DownloadedGallery.Kind.Image.raw,
                ),
            )
        }
    }

    /** iOS: `downloadGallery(_:limit:)` — `limit` caps to the newest N images. */
    fun downloadGallery(gallery: Gallery, limit: Int?) {
        ensureLoaded()
        onMain {
            if (!requireDownloadEntitlement()) return@onMain
            val id = gallery.id
            if (isGalleryDownloaded(id) || activeDownloads[id] != null) return@onMain
            val title = gallery.title?.takeIf { it.isNotEmpty() } ?: tr(R.string.gallery)
            activeDownloads = activeDownloads + (id to ActiveDownload(id, title, 0.02))
            fetchThenEnqueue(id, onEmpty = tr(R.string.gallery_has_no_images), isError = true, fetch = { DownloadsFetch.galleryImages(id, limit) }) { images, total ->
                PendingImageDownload(
                    entryId = id, title = title, entryTitle = gallery.title, mode = PendingImageDownload.MODE_NEW,
                    images = images, studioName = gallery.studio?.name, performerNames = gallery.performers.orEmpty().map { it.name },
                    serverImageCount = total, sourceKind = DownloadedGallery.Kind.Gallery.raw,
                )
            }
        }
    }

    /** iOS: `downloadTagImages(tagId:tagName:limit:)` — stored as entry `tag-<id>`. */
    fun downloadTagImages(tagId: String, tagName: String, limit: Int?) {
        ensureLoaded()
        onMain {
            if (!requireDownloadEntitlement()) return@onMain
            val entryId = "tag-$tagId"
            if (isGalleryDownloaded(entryId) || activeDownloads[entryId] != null) return@onMain
            activeDownloads = activeDownloads + (entryId to ActiveDownload(entryId, tagName, 0.02))
            fetchThenEnqueue(entryId, onEmpty = tr(R.string.empty_images_for_this_tag), isError = true, fetch = { DownloadsFetch.tagImages(tagId, limit) }) { images, total ->
                PendingImageDownload(
                    entryId = entryId, title = tagName, entryTitle = tagName, mode = PendingImageDownload.MODE_NEW,
                    images = images, serverImageCount = total, sourceKind = DownloadedGallery.Kind.Tag.raw,
                )
            }
        }
    }

    /** iOS: `syncGallery(id:limit:)` — fetches the newest images and stores the new ones. */
    fun syncGallery(id: String, limit: Int? = null) = syncEntry(id, limit, expectTag = false)

    /** iOS: `syncTagImages(entryId:limit:)`. */
    fun syncTagImages(entryId: String, limit: Int? = null) = syncEntry(entryId, limit, expectTag = true)

    private fun syncEntry(id: String, limit: Int?, expectTag: Boolean) {
        ensureLoaded()
        onMain {
            if (!requireDownloadEntitlement()) return@onMain
            val existing = downloadedGallery(id) ?: return@onMain
            if (expectTag && existing.resolvedKind != DownloadedGallery.Kind.Tag) return@onMain
            if (!expectTag && existing.isSingleImage) return@onMain
            if (activeDownloads[id] != null) return@onMain
            activeDownloads = activeDownloads + (id to ActiveDownload(id, existing.displayTitle, 0.02))
            val known = existing.images.map { it.id }.toSet()
            val token = newToken(id)
            scope.launch {
                val (images, total) = fetchOrNotify(id, token) {
                    if (expectTag) DownloadsFetch.tagImages(id.removePrefix("tag-"), limit) else DownloadsFetch.galleryImages(id, limit)
                } ?: return@launch
                if (isStale(id, token)) return@launch
                val fresh = images.filter { it.id !in known }
                if (fresh.isEmpty()) {
                    activeDownloads = activeDownloads - id
                    updateGallery(id) { it.copy(serverImageCount = total) }
                    notify(tr(R.string.already_up_to_date))
                    return@launch
                }
                enqueueImages(PendingImageDownload(
                    entryId = id, title = existing.displayTitle, entryTitle = existing.title, mode = PendingImageDownload.MODE_SYNC,
                    images = fresh.mapNotNull { pendingImage(it) }, serverImageCount = total, sourceKind = existing.sourceKind,
                ))
            }
        }
    }

    /** iOS: `downloadFilterImages` — newest images of a saved image filter, entry `filter-<id>`. */
    fun downloadFilterImages(filterId: String, filterName: String, imageFilter: JsonObject, limit: Int?) {
        ensureLoaded()
        onMain {
            if (!requireDownloadEntitlement()) return@onMain
            val entryId = "filter-$filterId"
            if (activeDownloads[entryId] != null) return@onMain
            val known = downloadedGallery(entryId)?.images?.map { it.id }?.toSet().orEmpty()
            activeDownloads = activeDownloads + (entryId to ActiveDownload(entryId, filterName, 0.02))
            val token = newToken(entryId)
            scope.launch {
                val (images, total) = fetchOrNotify(entryId, token) { DownloadsFetch.filterImages(imageFilter, limit) } ?: return@launch
                if (isStale(entryId, token)) return@launch
                val fresh = images.filter { it.id !in known }
                if (fresh.isEmpty()) {
                    activeDownloads = activeDownloads - entryId
                    notify(if (images.isEmpty()) tr(R.string.empty_images_for_this_filter) else tr(R.string.already_up_to_date))
                    return@launch
                }
                enqueueImages(PendingImageDownload(
                    entryId = entryId, title = filterName, entryTitle = filterName, mode = PendingImageDownload.MODE_FILTER,
                    images = fresh.mapNotNull { pendingImage(it) }, serverImageCount = total,
                    sourceKind = DownloadedGallery.Kind.Tag.raw,
                ))
            }
        }
    }

    private var titleBackfillRunning = false
    private var titleBackfillDone = false

    /**
     * Images downloaded before the file-name fallback were stored with `title = null` and showed
     * "Untitled". Looks them up once per launch — matched by id AND `created_at`, so another active
     * server can never rename them — and stores the file-name title. Offline it retries next time.
     */
    fun backfillMissingImageTitles() {
        ensureLoaded()
        onMain {
            if (titleBackfillDone || titleBackfillRunning) return@onMain
            val missing = galleryDownloads.flatMap { entry -> entry.images.filter { it.title.isNullOrBlank() && it.createdAt != null } }
            if (missing.isEmpty()) { titleBackfillDone = true; return@onMain }
            titleBackfillRunning = true
            val key = storeKey
            scope.launch {
                val found = DownloadsFetch.imageDownloadTitles(missing.map { it.id }.distinct())
                titleBackfillRunning = false
                if (found == null || key != storeKey) return@launch
                // Done once every candidate resolved; a miss (e.g. another server active) retries later.
                titleBackfillDone = missing.all { found[it.id]?.first == it.createdAt }
                var changed = false
                galleryDownloads = galleryDownloads.map { entry ->
                    var entryChanged = false
                    val images = entry.images.map { image ->
                        val hit = found[image.id]
                        if (image.title.isNullOrBlank() && hit != null && hit.first == image.createdAt) {
                            entryChanged = true
                            image.copy(title = hit.second)
                        } else image
                    }
                    if (!entryChanged) return@map entry
                    changed = true
                    val title = if (entry.isSingleImage && entry.title.isNullOrBlank()) images.firstOrNull()?.title else entry.title
                    entry.copy(images = images, title = title)
                }
                if (changed) saveGalleryMetadata()
            }
        }
    }

    private fun fetchThenEnqueue(
        entryId: String,
        onEmpty: String,
        isError: Boolean,
        fetch: suspend () -> Pair<List<StashImage>, Int>,
        build: (List<PendingImage>, Int) -> PendingImageDownload,
    ) {
        val token = newToken(entryId)
        scope.launch {
            val (images, total) = fetchOrNotify(entryId, token) { fetch() } ?: return@launch
            if (isStale(entryId, token)) return@launch
            val pending = images.mapNotNull { pendingImage(it) }
            if (pending.isEmpty()) {
                activeDownloads = activeDownloads - entryId
                notify(onEmpty, isError)
                return@launch
            }
            enqueueImages(build(pending, total))
        }
    }

    /** A failed list request is an error, not an empty or complete set. */
    private suspend fun <T : Any> fetchOrNotify(entryId: String? = null, token: Long = 0, fetch: suspend () -> T): T? = try {
        fetch()
    } catch (e: kotlinx.coroutines.CancellationException) {
        throw e
    } catch (e: Exception) {
        if (entryId == null || !isStale(entryId, token)) {
            entryId?.let { activeDownloads = activeDownloads - it }
            notify(tr(R.string.error_download), true)
        }
        null
    }

    private fun newToken(entryId: String): Long = (++tokenCounter).also { entryTokens[entryId] = it }

    private fun isStale(entryId: String, token: Long): Boolean =
        entryTokens[entryId] != token || activeDownloads[entryId] == null

    private fun enqueueImages(pending: PendingImageDownload) {
        DownloadsEngine.enqueueImages(Prefs.appContext, pending)
    }

    private fun pendingImage(image: StashImage): PendingImage? {
        val url = image.imageURL ?: return null
        val file = image.visualFiles?.firstOrNull()
        return PendingImage(
            id = image.id,
            url = url,
            ext = DownloadsMetadataCodec.imageFileExtension(file?.basename, file?.path, image.paths?.image),
            title = image.downloadTitle,
            createdAt = image.createdAt,
            isVideo = image.isVideo,
            performerNames = image.performers.orEmpty().mapNotNull { it.name },
            tagNames = image.tags.orEmpty().mapNotNull { it.name },
        )
    }

    private fun updateGallery(id: String, transform: (DownloadedGallery) -> DownloadedGallery) {
        val index = galleryDownloads.indexOfFirst { it.id == id }
        if (index < 0) return
        galleryDownloads = galleryDownloads.toMutableList().also { it[index] = transform(it[index]) }
        saveGalleryMetadata()
    }

    // MARK: - Worker callbacks (main thread)

    internal fun workerStarted(serverKey: String, id: String, title: String, isScene: Boolean) {
        if (isScene && "scene-$id" !in runningSceneKeys) runningSceneKeys += DownloadsPendingStore.sceneKey(serverKey, id)
        if (serverKey != storeKey) return
        if (activeDownloads[id] == null) activeDownloads = activeDownloads + (id to ActiveDownload(id, title, if (isScene) 0.05 else 0.02))
        if (isScene) queuedSceneIds = queuedSceneIds - id
    }

    internal fun updateActive(serverKey: String, id: String, transform: (ActiveDownload) -> ActiveDownload) {
        if (serverKey != storeKey) return
        val current = activeDownloads[id] ?: return
        activeDownloads = activeDownloads + (id to transform(current))
    }

    /** iOS: `sampleSpeed` — bytes/s, sampled at most once a second. */
    internal fun sampleSpeed(id: String, written: Long): Double {
        val now = System.currentTimeMillis()
        val previous = speedSamples[id] ?: run { speedSamples[id] = now to written; return 0.0 }
        val elapsed = (now - previous.first) / 1000.0
        if (elapsed < 1) return activeDownloads[id]?.speed ?: 0.0
        speedSamples[id] = now to written
        val delta = (written - previous.second).toDouble()
        return if (delta > 0) delta / elapsed else 0.0
    }

    /** Suspends until the metadata is on disk, so the pending job is dropped only after that. */
    internal suspend fun sceneCommitted(serverKey: String, meta: DownloadedScene) {
        val dir = folderFor(serverKey)
        if (serverKey == storeKey) {
            setScenes(downloads.filter { it.id != meta.id } + meta)
            activeDownloads = activeDownloads - meta.id
            val snapshot = downloads
            withContext(writer) { DownloadsStore.writeScenes(dir, snapshot) }
        } else {
            withContext(writer) {
                val list = DownloadsStore.readScenes(dir).orEmpty()
                DownloadsStore.writeScenes(dir, list.filter { it.id != meta.id } + meta)
            }
            // Its server became active while the file was written.
            if (serverKey == storeKey && !isDownloaded(meta.id)) { setScenes(downloads + meta); activeDownloads = activeDownloads - meta.id; saveMetadata() }
        }
        finishSceneDownload(serverKey, meta.id)
    }

    /** [title]: set when the transfer was given up, for the message; null for a cancel. */
    internal fun sceneFailed(serverKey: String, id: String, title: String? = null) {
        if (serverKey == storeKey) activeDownloads = activeDownloads - id
        title?.let { notify("${tr(R.string.error_download)}: $it", true) }
        finishSceneDownload(serverKey, id)
    }

    /** Commits stored images of an image worker (iOS completion blocks of the image downloads). */
    internal suspend fun imagesCommitted(serverKey: String, p: PendingImageDownload, stored: List<DownloadedGalleryImage>) {
        val id = p.entryId
        val dir = folderFor(serverKey)
        if (serverKey == storeKey) {
            entryTokens.remove(id)
            speedSamples.remove(id)
            activeDownloads = activeDownloads - id
            galleryDownloads = DownloadsImageCommit.merge(galleryDownloads, p, stored, AppleDate.now())
            val snapshot = galleryDownloads
            withContext(writer) { DownloadsStore.writeGalleries(dir, snapshot) }
        } else {
            withContext(writer) {
                val read = DownloadsStore.readGalleries(dir)
                if (read !is DownloadsStore.Read.Unreadable) {
                    DownloadsStore.writeGalleries(dir, DownloadsImageCommit.merge(read.orEmpty(), p, stored, AppleDate.now()))
                }
            }
            if (serverKey == storeKey) galleryDownloads = DownloadsStore.readGalleries(dir).orEmpty()
        }
        if (stored.isEmpty()) {
            withContext(Dispatchers.IO) { DownloadsEngine.discardImageFiles(dir, p) }
            notify(tr(R.string.error_download), true)
            return
        }
        notify(
            when {
                stored.size < p.images.size -> tr(R.string.downloaded_arg_of_arg_images_sync_rest, stored.size, p.images.size)
                p.mode == PendingImageDownload.MODE_SYNC -> tr(R.string.added_arg_new_image_s, stored.size)
                p.mode == PendingImageDownload.MODE_FILTER -> tr(R.string.added_arg_image_s_from, stored.size, p.title)
                p.mode == PendingImageDownload.MODE_IMAGE -> tr(R.string.image_downloaded)
                else -> tr(R.string.downloaded_arg_image_s, stored.size)
            },
            isError = stored.size < p.images.size,
        )
    }

    internal fun imagesFailed(serverKey: String, id: String) {
        if (serverKey != storeKey) return
        entryTokens.remove(id)
        activeDownloads = activeDownloads - id
        speedSamples.remove(id)
    }

    // MARK: - Helpers

    /** iOS: `requireDownloadEntitlement()` — stashy+ gate with toast and paywall. */
    fun requireDownloadEntitlement(): Boolean {
        if (!ServerAccess.canDownload) {
            notify(tr(R.string.error_account_not_allowed), isError = true)
            return false
        }
        if (StashyPlus.isUnlocked) return true
        de.letzgo.stashy.ui.tools.showToast(tr(R.string.hint_downloads_are_part_of_stashy))
        runCatching { de.letzgo.stashy.ui.tools.openStashyPlusPaywall() }
        return false
    }

    @Suppress("UNUSED_PARAMETER")
    private fun notify(message: String, isError: Boolean = false) = onMain { de.letzgo.stashy.ui.tools.showToast(message) }

    private fun onMain(block: () -> Unit) {
        if (Looper.myLooper() == Looper.getMainLooper()) block() else scope.launch { block() }
    }
}
