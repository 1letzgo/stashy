package de.letzgo.stashy.data

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.coroutines.async
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject

/** iOS: `Statistics` (`stats { … }` + the standalone marker count). */
@Serializable
data class StashStatistics(
    @SerialName("scene_count") val sceneCount: Int = 0,
    @SerialName("image_count") val imageCount: Int = 0,
    @SerialName("gallery_count") val galleryCount: Int = 0,
    @SerialName("performer_count") val performerCount: Int = 0,
    @SerialName("studio_count") val studioCount: Int = 0,
    @SerialName("group_count") val groupCount: Int = 0,
    @SerialName("tag_count") val tagCount: Int = 0,
    @SerialName("total_o_count") val totalOCount: Int? = null,
    @SerialName("total_play_count") val totalPlayCount: Int? = null,
    @SerialName("scenes_played") val scenesPlayed: Int? = null,
    val sceneMarkerCount: Int? = null,
)

/**
 * Dashboard data (iOS: `StashDBViewModel.fetchStatistics`, `fetchSavedFilters`,
 * `fetch{Scenes,Performers,Studios,Galleries}ForHomeRow`).
 */
object DashboardRepository {
    private const val STATS_QUERY = "{ stats { scene_count image_count gallery_count performer_count studio_count group_count tag_count total_o_count total_play_count scenes_played } }"
    private const val MARKER_COUNT_QUERY = "{ findSceneMarkers(filter: { per_page: 1 }) { count } }"
    private const val CACHED_MARKER_COUNT_KEY = "cachedMarkerCount"

    /** Per-kind random seed like iOS (`random_<seed>`), stable for the session. */
    private val seed = (1..1_000_000).random()

    suspend fun statistics(): StashStatistics {
        val stats = GraphQL.decode(StashStatistics.serializer(), GraphQL.data(STATS_QUERY)["stats"] ?: throw GraphQLError.Query(tr(R.string.statistics_could_not_be_loaded)))
        val markers = runCatching { GraphQL.data(MARKER_COUNT_QUERY)["findSceneMarkers"].obj?.get("count").stringOrNull?.toIntOrNull() }.getOrNull()
        markers?.let { Prefs.setInt(Prefs.serverKey(CACHED_MARKER_COUNT_KEY), it) }
        return stats.copy(sceneMarkerCount = markers ?: Prefs.int(Prefs.serverKey(CACHED_MARKER_COUNT_KEY)).takeIf { it > 0 })
    }


    private fun filter(perPage: Int, sort: String, direction: String) = FindFilter(1, perPage, if (sort == "random") "random_$seed" else sort, direction)

    /** iOS `fetchScenesForHomeRow` — [sceneFilter] is the sanitised default dashboard filter. */
    suspend fun scenes(type: HomeRowType, limit: Int, sceneFilter: JsonObject?): List<Scene> {
        val (sort, dir) = when (type) {
            HomeRowType.LastPlayed -> "last_played_at" to "DESC"
            HomeRowType.LastAdded3Min -> "created_at" to "DESC"
            HomeRowType.Newest3Min -> "date" to "DESC"
            HomeRowType.MostViewed3Min -> "play_count" to "DESC"
            HomeRowType.TopCounter3Min -> "o_counter" to "DESC"
            HomeRowType.TopRating3Min -> "rating" to "DESC"
            HomeRowType.Random -> "random" to "DESC"
            else -> return emptyList()
        }
        return ScenesRepository.find(filter(limit, sort, dir), sceneFilter ?: buildJsonObject { }).items
    }

    suspend fun performers(type: HomeRowType, limit: Int): List<Performer> {
        val sort = when (type) {
            HomeRowType.NewPerformers -> "created_at"
            HomeRowType.PerformersHighestSceneCount -> "scenes_count"
            HomeRowType.PerformersHighestOCount -> "o_counter"
            HomeRowType.PerformersHighestRating -> "rating"
            else -> return emptyList()
        }
        return findPage("findPerformers", "findPerformers", "performers", Performer.serializer(), filter(limit, sort, "DESC"), "performer_filter", buildJsonObject { }).items
    }

    suspend fun studios(type: HomeRowType, limit: Int): List<Studio> {
        val sort = when (type) {
            HomeRowType.NewStudios -> "created_at"
            HomeRowType.StudiosHighestSceneCount -> "scenes_count"
            else -> return emptyList()
        }
        return findPage("findStudios", "findStudios", "studios", Studio.serializer(), filter(limit, sort, "DESC")).items
    }

    suspend fun galleries(type: HomeRowType, limit: Int): List<Gallery> {
        val sort = when (type) {
            HomeRowType.NewGalleries -> "created_at"
            HomeRowType.RecentlyUpdatedGalleries -> "updated_at"
            HomeRowType.GalleriesHighestImageCount -> "images_count"
            else -> return emptyList()
        }
        return findPage("findGalleries", "findGalleries", "galleries", Gallery.serializer(), filter(limit, sort, "DESC")).items
    }

    // MARK: Custom rows (a saved filter's criteria, or none for a row built from a sort)

    suspend fun customScenes(limit: Int, sort: Pair<String, String>, criteria: JsonObject): List<Scene> =
        ScenesRepository.find(filter(limit, sort.first, sort.second), criteria).items

    suspend fun customPerformers(limit: Int, sort: Pair<String, String>, criteria: JsonObject): List<Performer> =
        findPage("findPerformers", "findPerformers", "performers", Performer.serializer(), filter(limit, sort.first, sort.second), "performer_filter", criteria).items

    suspend fun customStudios(limit: Int, sort: Pair<String, String>, criteria: JsonObject): List<Studio> =
        findPage("findStudios", "findStudios", "studios", Studio.serializer(), filter(limit, sort.first, sort.second), "studio_filter", criteria).items

    suspend fun customGalleries(limit: Int, sort: Pair<String, String>, criteria: JsonObject): List<Gallery> =
        findPage("findGalleries", "findGalleries", "galleries", Gallery.serializer(), filter(limit, sort.first, sort.second), "gallery_filter", criteria).items
}

/** iOS `fetchCustomFilterHomeRow` — the first page of a dashboard row the user built. */
object CustomHomeRows {
    /**
     * Sort of a row from a saved filter: the filter's own when the app knows it, a field it does
     * not know only on Stash 0.32+, else the kind's default. For You is no server sort.
     */
    fun sort(filter: SavedFilter, mode: FilterMode, supports032: Boolean = ServerCapabilities.supports032): Pair<String, String> {
        val option = filter.resolvedSort(mode)
        if (option != null && !option.isForYou) return option.field to option.direction
        val pair = filter.encodedSortPair
        if (supports032 && pair != null && pair.first != SortOption.FOR_YOU_FIELD) return pair.first to pair.second.uppercase()
        return when (mode) {
            FilterMode.Performers, FilterMode.Studios -> "name" to "ASC"
            else -> "date" to "DESC"
        }
    }
}

/** iOS: `StashDBViewModel.search*Async` used by `UniversalSearchView`. */
object UniversalSearchRepository {
    private fun f(q: String, limit: Int, sort: String, dir: String) = FindFilter(1, limit, sort, dir, q)

    suspend fun performers(q: String, limit: Int) = findPage("findPerformers", "findPerformers", "performers", Performer.serializer(), f(q, limit, "name", "ASC")).items
    suspend fun studios(q: String, limit: Int) = findPage("findStudios", "findStudios", "studios", Studio.serializer(), f(q, limit, "name", "ASC")).items
    suspend fun groups(q: String, limit: Int) = findPage("findGroups", "findGroups", "groups", StashGroup.serializer(), f(q, limit, "name", "ASC")).items
    /** Most-used first (Tags catalog scene-count sort). */
    suspend fun tags(q: String, limit: Int) = findPage("findTags", "findTags", "tags", Tag.serializer(), f(q, limit, "scenes_count", "DESC")).items
    /**
     * iOS `searchScenesAsync`: Stash's `q` (title, details, path, …) plus a match on the studio
     * code, which `q` does not cover. Exact code hits lead, then the `q` hits, then partial code hits.
     */
    suspend fun scenes(q: String, limit: Int): List<Scene> = kotlinx.coroutines.coroutineScope {
        val text = async { findPage("findScenes", "findScenes", "scenes", Scene.serializer(), f(q, limit, "date", "DESC")).items }
        val code = async { runCatching { scenesByCode(q, limit) }.getOrDefault(emptyList()) }
        mergeSceneHits(text.await(), code.await(), q, limit)
    }

    /** Scenes whose studio code contains [q] (`code` criterion, INCLUDES), each with its code. */
    private suspend fun scenesByCode(q: String, limit: Int): List<Pair<Scene, String?>> {
        val needle = q.trim()
        if (needle.isEmpty()) return emptyList()
        val variables = buildJsonObject {
            put("filter", FindFilter(1, limit, "date", "DESC").json())
            put("scene_filter", vars("code" to mapOf("value" to needle, "modifier" to "INCLUDES")))
        }
        val list = GraphQL.named("findScenesByCode", variables)["findScenes"].obj?.get("scenes") as? JsonArray ?: return emptyList()
        return list.map { GraphQL.decode(Scene.serializer(), it) to it.obj?.get("code").stringOrNull }
    }

    private fun mergeSceneHits(text: List<Scene>, code: List<Pair<Scene, String?>>, q: String, limit: Int): List<Scene> {
        val needle = q.trim()
        val (exact, partial) = code.partition { it.second?.trim()?.equals(needle, ignoreCase = true) == true }
        return (exact.map { it.first } + text + partial.map { it.first }).distinctBy { it.id }.take(limit)
    }
    suspend fun images(q: String, limit: Int) = findPage("findImages", "findImages", "images", StashImage.serializer(), f(q, limit, "date", "DESC")).items
    suspend fun galleries(q: String, limit: Int) = findPage("findGalleries", "findGalleries", "galleries", Gallery.serializer(), f(q, limit, "date", "DESC")).items
    suspend fun markers(q: String, limit: Int) = findPage("findSceneMarkers", "findSceneMarkers", "scene_markers", SceneMarker.serializer(), f(q, limit, "title", "ASC")).items
}

/** iOS: `StashQueuedJob`. */
@Serializable
data class StashQueuedJob(
    val id: String,
    val status: String,
    val subTasks: List<String>? = null,
    val description: String? = null,
    val progress: Double? = null,
    val startTime: String? = null,
    val endTime: String? = null,
    val addTime: String? = null,
    val error: String? = null,
) {
    val isRunning get() = status == "RUNNING"
    val isQueued get() = status == "READY"
    /** Running or waiting — can still be cancelled. */
    val isActive get() = isRunning || isQueued || status == "STOPPING"
}

/** iOS: `LibraryCleanupCandidate`. */
data class LibraryCleanupCandidate(val id: String, val name: String, val isUnused: Boolean)

/** iOS: server tasks of `StashDBViewModel` (~6900–7300) + `LibraryCleanupRepository`. */
object ServerTasksRepository {
    /** iOS `ServerTaskResult`: whether the server took the task, else its own message. */
    data class TaskResult(val ok: Boolean, val error: String? = null)

    /** iOS `runServerTask` — one task mutation; GraphQL errors come back as the server's text. */
    suspend fun runTask(mutation: String, input: Map<String, Any?>? = null): TaskResult = try {
        GraphQL.named(mutation, input?.let { vars("input" to it) })
        TaskResult(true)
    } catch (e: GraphQLError.Query) {
        TaskResult(false, e.serverMessages.joinToString("\n").ifEmpty { e.message })
    } catch (e: Exception) {
        TaskResult(false, e.message)
    }

    /**
     * iOS `startServerTask`: one job with the chosen options on [scope] (Scan / Generate / Auto
     * Tag pages). [serverId] is the server the choice was made on. Everything that keeps the
     * scope from being sent as chosen ends here with a message, and nothing is started.
     */
    suspend fun start(kind: ServerTaskKind, selection: Map<String, Boolean>, scope: ServerTaskScope, serverId: String?): TaskResult =
        startWith(kind, kind.input(kind.selection(selection, scope)), scope, serverId)

    private suspend fun startWith(kind: ServerTaskKind, base: Map<String, Any>, scope: ServerTaskScope, serverId: String?): TaskResult {
        val input = try {
            val folders = if (scope.needsLibraryFolders) ServerFolders.libraryFolders() else emptyList()
            if (ServerConfigManager.activeConfig?.id != serverId) return TaskResult(false, tr(R.string.hint_server_did_not_start_task))
            scope.addTo(base, kind, folders, ServerCapabilities.supports031)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: ServerTaskScope.Failure) {
            return TaskResult(false, e.text)
        } catch (e: Exception) {
            return TaskResult(false, tr(R.string.error_check_library_folders_arg, ServerFolders.message(e)))
        }
        return runTask(kind.mutation, input)
    }

    /** iOS `rescanScene`: reads a scene's files again, also when they have not changed (Stash's own scene Rescan). */
    suspend fun rescanScene(sceneId: String): TaskResult {
        val serverId = ServerConfigManager.activeConfig?.id
        val files = try {
            ServerFolders.filePaths(sceneId)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            return TaskResult(false, ServerFolders.message(e))
        }
        return startWith(ServerTaskKind.Scan, mapOf("rescan" to true), ServerTaskScope.Files(files), serverId)
    }

    /**
     * iOS `autoTagPerformer`: Auto Tag for one performer (Stash's own performer page). Stash skips a
     * performer with "Ignore auto tag" without a word and still reports a job, so that is checked
     * first. [serverId] is the server the performer page was opened on.
     */
    suspend fun autoTagPerformer(performerId: String, serverId: String?): TaskResult {
        // Before the check too: the id means someone else on another server.
        if (ServerConfigManager.activeConfig?.id != serverId) return TaskResult(false, tr(R.string.hint_server_did_not_start_task))
        val ignores = try {
            ServerFolders.ignoresAutoTag(performerId)
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            return TaskResult(false, ServerFolders.message(e))
        }
        return when (ignores) {
            null -> TaskResult(false, tr(R.string.hint_server_did_not_start_task))
            true -> TaskResult(false, tr(R.string.error_performer_ignores_auto_tag))
            false -> startWith(ServerTaskKind.AutoTag, emptyMap(), ServerTaskScope.OnePerformer(performerId), serverId)
        }
    }

    /** Removes database entries whose files are gone. [dryRun] only logs what it would remove. */
    suspend fun clean(dryRun: Boolean) = runTask("metadataClean", mapOf("dryRun" to dryRun))

    /** Deletes generated files without a database entry (the web UI's defaults: everything). */
    suspend fun cleanGenerated() = runTask("metadataCleanGenerated", mapOf(
        "blobFiles" to true, "sprites" to true, "screenshots" to true, "transcodes" to true,
        "markers" to true, "imageThumbnails" to true, "dryRun" to false,
    ))

    suspend fun optimiseDatabase() = runTask("optimiseDatabase")

    /** Writes a backup into the server's backup folder; nothing is downloaded. */
    suspend fun backupDatabase() = runTask("backupDatabase", mapOf("download" to false))

    /** The Identify page's job: exactly [selection], with the setup's pass-through parts. */
    suspend fun identify(setup: IdentifyServerSetup, selection: IdentifySelection): TaskResult =
        runTask("metadataIdentify", setup.input(selection))

    /** What a play button would start, or why it cannot. */
    sealed interface DirectSelection {
        class Ready(val selection: Map<String, Boolean>) : DirectSelection
        class Refused(val text: String) : DirectSelection
    }

    /**
     * The play button beside Scan, Generate and Auto Tag: what the task's page would start for the
     * whole library, without opening it (the remembered options, else the server's). [serverId] is
     * the server the button was tapped on; after a switch nothing starts.
     */
    suspend fun directSelection(kind: ServerTaskKind, serverId: String): DirectSelection {
        fun switched() = ServerConfigManager.activeConfig?.id != serverId
        if (switched()) return DirectSelection.Refused(tr(R.string.hint_server_did_not_start_task))
        val selection = ServerTaskOptionsStore.saved(kind) ?: ServerTaskOptionsStore.fetchServerDefaults()?.get(kind) ?: kind.fallbackSelection
        // The defaults may have come from the other server by now.
        if (switched()) return DirectSelection.Refused(tr(R.string.hint_server_did_not_start_task))
        if (!kind.canStart(kind.selection(selection, ServerTaskScope.Library))) return DirectSelection.Refused(tr(R.string.hint_turn_on_one_option_to_start))
        return DirectSelection.Ready(selection)
    }

    suspend fun startDirectly(kind: ServerTaskKind, serverId: String): TaskResult = when (val direct = directSelection(kind, serverId)) {
        is DirectSelection.Refused -> TaskResult(false, direct.text)
        is DirectSelection.Ready -> start(kind, direct.selection, ServerTaskScope.Library, serverId)
    }

    /** The play button beside Identify, like [startDirectly]. Hands over the names of the sources it started with. */
    suspend fun identifyDirectly(serverId: String): Pair<TaskResult, List<String>> {
        fun refused(text: String) = TaskResult(false, text) to emptyList<String>()
        if (ServerConfigManager.activeConfig?.id != serverId) return refused(tr(R.string.hint_server_did_not_start_task))
        val saved = IdentifySelectionStore.saved()
        val setup = try {
            IdentifySelectionStore.fetchSetup()
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (e: Exception) {
            return refused(tr(R.string.hint_server_did_not_start_task))
        } ?: return refused(tr(R.string.empty_identify_sources))
        // The setup was read from another server than the one asked for.
        if (ServerConfigManager.activeConfig?.id != serverId) return refused(tr(R.string.hint_server_did_not_start_task))
        val selection = saved?.let { setup.aligned(it) } ?: setup.defaults
        if (!selection.hasSourceOn) return refused(tr(R.string.hint_turn_on_one_source))
        return identify(setup, selection) to setup.names(selection)
    }

    /** Running first, then stopping, queued, finished (iOS `fetchJobQueue`). */
    suspend fun jobQueue(): List<StashQueuedJob>? = runCatching {
        val list = GraphQL.decode(ListSerializer(StashQueuedJob.serializer()), GraphQL.named("jobQueue")["jobQueue"]?.takeIf { it !is kotlinx.serialization.json.JsonNull } ?: kotlinx.serialization.json.JsonArray(emptyList()))
        fun rank(j: StashQueuedJob) = if (j.isRunning) 0 else if (j.status == "STOPPING") 1 else if (j.isQueued) 2 else 3
        list.sortedWith(compareBy<StashQueuedJob> { rank(it) }.thenBy { it.id.toIntOrNull() ?: 0 })
    }.getOrNull()

    suspend fun stopJob(id: String): Boolean = runCatching { GraphQL.named("stopJob", vars("id" to id))["stopJob"].stringOrNull == "true" }.getOrDefault(false)

    // MARK: Library cleanup

    private fun counted(o: JsonObject): LibraryCleanupCandidate {
        fun n(k: String) = o[k].stringOrNull?.toIntOrNull() ?: 0
        val unused = n("scene_count") == 0 && n("image_count") == 0 && n("gallery_count") == 0 &&
            n("performer_count") == 0 && n("group_count") == 0 && o["child_studios"].arr.isNullOrEmpty()
        return LibraryCleanupCandidate(o["id"].stringOrNull.orEmpty(), o["name"].stringOrNull.orEmpty(), unused)
    }

    /** All pages (500 each, max 60), falling back to the basic query on servers without `group_count`. */
    private suspend fun fetchAll(full: String, basic: String, field: String, list: String): List<LibraryCleanupCandidate> {
        var name = full
        val collected = mutableListOf<JsonObject>()
        var page = 1
        while (true) {
            val obj = try {
                GraphQL.named(name, vars("page" to page, "perPage" to 500))[field].obj
            } catch (e: Exception) {
                if (name == full) { name = basic; collected.clear(); page = 1; continue } else throw e
            }
            val items = obj?.get(list).arr.orEmpty().mapNotNull { it.obj }
            val total = obj?.get("count").stringOrNull?.toIntOrNull() ?: 0
            collected += items
            if (items.size < 500 || (total > 0 && collected.size >= total) || ++page > 60) break
        }
        return collected.map(::counted)
    }

    suspend fun unusedTags(): List<LibraryCleanupCandidate> {
        val all = mutableListOf<Tag>()
        var page = 1
        while (true) {
            val res = findPage("findTags", "findTags", "tags", Tag.serializer(), FindFilter(page, 500, "name", "ASC"))
            all += res.items
            if (res.items.size < 500 || (res.count > 0 && all.size >= res.count) || ++page > 60) break
        }
        return all.filter { (it.sceneCount ?: 0) == 0 && (it.imageCount ?: 0) == 0 && (it.galleryCount ?: 0) == 0 && (it.performerCount ?: 0) == 0 && (it.sceneMarkerCount ?: 0) == 0 }
            .map { LibraryCleanupCandidate(it.id, it.name, true) }
    }

    suspend fun unusedPerformers() = fetchAll("cleanupPerformers", "cleanupPerformersBasic", "findPerformers", "performers").filter { it.isUnused }
    suspend fun unusedStudios() = fetchAll("cleanupStudios", "cleanupStudiosBasic", "findStudios", "studios").filter { it.isUnused }

    /** `tagsDestroy` / `performersDestroy` / `studiosDestroy`. */
    suspend fun destroy(mutation: String, ids: List<String>): Boolean {
        if (ids.isEmpty()) return true
        val ok = GraphQL.named(mutation, vars("ids" to ids))[mutation].stringOrNull == "true"
        if (ok) postDestroyed(mutation, ids)
        return ok
    }

    /** Removes the destroyed items from Home's rows (tags only change the statistics). */
    fun postDestroyed(mutation: String, ids: List<String>) {
        when (mutation) {
            "performersDestroy" -> ids.forEach { LibraryEvents.post(LibraryEvent.PerformerDeleted(it)) }
            "studiosDestroy" -> ids.forEach { LibraryEvents.post(LibraryEvent.StudioDeleted(it)) }
        }
        LibraryEvents.post(LibraryEvent.StatsChanged)
    }
}
