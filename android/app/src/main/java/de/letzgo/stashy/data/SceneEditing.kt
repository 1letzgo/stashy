package de.letzgo.stashy.data

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import kotlinx.coroutines.launch
import kotlinx.coroutines.delay
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.intOrNull
import kotlinx.serialization.json.jsonPrimitive

/**
 * iOS `TagCountContext`: what a tag picker edits, so which of a tag's counts each row shows and
 * the list is ordered by (a performer's tags count performers, a gallery's galleries, …).
 * Studios have none on either platform.
 */
enum class TagCountContext(
    val sortField: String,
    @androidx.annotation.StringRes private val one: Int,
    @androidx.annotation.StringRes private val many: Int,
) {
    Scenes("scenes_count", R.string.arg_count_scene, R.string.arg_count_scenes),
    Performers("performers_count", R.string.arg_count_performer, R.string.arg_count_performers),
    Galleries("galleries_count", R.string.arg_count_gallery, R.string.arg_count_galleries),
    Images("images_count", R.string.arg_count_image, R.string.arg_count_images),
    Markers("scene_markers_count", R.string.arg_count_marker, R.string.arg_count_markers),
    Groups("groups_count", R.string.arg_count_group, R.string.arg_count_groups);

    fun count(tag: Tag): Int? = when (this) {
        Scenes -> tag.sceneCount
        Performers -> tag.performerCount
        Galleries -> tag.galleryCount
        Images -> tag.imageCount
        Markers -> tag.sceneMarkerCount
        Groups -> tag.groupCount
    }

    /** "3 performers", "1 gallery" … */
    fun label(count: Int): String = tr(if (count == 1) one else many, count)

    /** The row's text, null when the server did not send the count. */
    fun label(tag: Tag): String? = count(tag)?.let(::label)
}

/**
 * Inline documents iOS keeps in `GraphQLQueries.swift` (the shared `.graphql` files cover the
 * rest: `sceneSaveActivity`, `sceneAddPlay`, `sceneIncrementO`, `metadataIdentify`, …).
 */
object SceneQueries {
    const val sceneUpdateRating = "mutation SceneUpdate(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id rating100 } }"
    const val sceneUpdateOrganized = "mutation SceneUpdate(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id organized } }"
    const val sceneUpdatePerformers = "mutation SceneUpdate(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id performers { id name scene_count gallery_count o_counter updated_at } } }"
    const val sceneUpdateStudio = "mutation SceneUpdate(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id studio { id name updated_at } } }"
    const val sceneUpdateTags = "mutation SceneUpdate(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id tags { id name } } }"
    const val sceneUpdateGroups = "mutation SceneUpdate(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id groups { group { id name updated_at front_image_path } scene_index } } }"
    const val sceneUpdateGalleries = "mutation SceneUpdate(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id galleries { id title date image_count updated_at cover { id paths { thumbnail } } } } }"
    const val findProductionDate = "query FindSceneProductionDate(\$id: ID!) { findScene(id: \$id) { id production_date } }"
    const val sceneUpdateProductionDate = "mutation SceneUpdateProductionDate(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id production_date } }"
    const val sceneUpdateTitleDetails = "mutation SceneUpdate(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id title details } }"
    const val sceneUpdateCoverImage = "mutation SceneUpdate(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id } }"
    const val sceneMarkerCreate = "mutation SceneMarkerCreate(\$input: SceneMarkerCreateInput!) { sceneMarkerCreate(input: \$input) { id title seconds screenshot } }"
    const val sceneMarkerUpdate = "mutation SceneMarkerUpdate(\$input: SceneMarkerUpdateInput!) { sceneMarkerUpdate(input: \$input) { id title seconds end_seconds } }"
    const val sceneMarkerDestroy = "mutation SceneMarkerDestroy(\$id: ID!) { sceneMarkerDestroy(id: \$id) }"
    const val deleteFiles = "mutation DeleteFiles(\$ids: [ID!]!) { deleteFiles(ids: \$ids) }"
    const val findGroupsForScene = "query FindGroups(\$filter: FindFilterType) { findGroups(filter: \$filter) { groups { id name updated_at front_image_path scene_count } } }"
    const val findGalleriesForScene = "query FindGalleries(\$filter: FindFilterType, \$gallery_filter: GalleryFilterType) { findGalleries(filter: \$filter, gallery_filter: \$gallery_filter) { galleries { id title date image_count updated_at cover { id paths { thumbnail } } } } }"
    const val performerCreate = "mutation PerformerCreate(\$input: PerformerCreateInput!) { performerCreate(input: \$input) { id name scene_count gallery_count updated_at } }"
    const val studioCreate = "mutation StudioCreate(\$input: StudioCreateInput!) { studioCreate(input: \$input) { id name scene_count updated_at } }"
    const val groupCreate = "mutation GroupCreate(\$input: GroupCreateInput!) { groupCreate(input: \$input) { id name updated_at front_image_path scene_count } }"
    const val tagCreate = "mutation TagCreate(\$input: TagCreateInput!) { tagCreate(input: \$input) { id name scene_count } }"
    const val tagUpdateImage = "mutation TagUpdate(\$input: TagUpdateInput!) { tagUpdate(input: \$input) { id image_path } }"
    fun oCounterChange(field: String) = "mutation OCounterChange(\$id: ID!) { $field(id: \$id) }"
}

/** iOS: `StashDBViewModel.OCounterMutation`. */
enum class OCounterMutation { Increment, Decrement, Reset }

/** iOS: `StashJob` (`findJob`). */
data class StashJob(val id: String, val status: String, val description: String?, val error: String?)

/**
 * Scene detail reads and writes (iOS: the scene-related functions of `StashDBViewModel` —
 * `fetchSceneDetails`, `updateSceneResumeTime`, `addScenePlay`, `mutateSceneOCounter`,
 * `updateSceneRating`, the edit sheets' `updateScene*`, `createSceneMarker`,
 * `setSceneCoverImage`, `deleteSceneWithFiles`, `triggerIdentify`, `waitForJob` …).
 * All functions throw [GraphQLError] on failure; callers map that to a toast like iOS.
 */
object SceneEditing {
    private fun input(vararg pairs: Pair<String, Any?>) = vars("input" to pairs.toMap())

    /** iOS: `updateSceneResumeTime(sceneId:resumeTime:playDuration:)` — `sceneSaveActivity`. */
    suspend fun saveActivity(sceneId: String, resumeTime: Double?, playDuration: Double) {
        if (!TabManager.tracksActivity(sceneId)) return
        val v = buildJsonObject {
            put("id", JsonPrimitive(sceneId))
            resumeTime?.let { put("resume_time", JsonPrimitive(round2(it))) }
            put("playDuration", JsonPrimitive(round2(maxOf(0.0, playDuration))))
        }
        GraphQL.named("sceneSaveActivity", v)
    }

    /** "Mark as Finished": resets the resume point, even when "Track activity" is off. Never adds a play. */
    suspend fun clearResumeTime(sceneId: String) {
        GraphQL.named("sceneSaveActivity", buildJsonObject {
            put("id", JsonPrimitive(sceneId))
            put("resume_time", JsonPrimitive(0))
            put("playDuration", JsonPrimitive(0))
        })
    }

    private fun round2(v: Double) = Math.round(v * 100) / 100.0

    /** iOS: `addScenePlay` — returns the new count. */
    suspend fun addPlay(sceneId: String): Int? {
        if (!TabManager.tracksActivity(sceneId)) return null
        val data = GraphQL.named("sceneAddPlay", vars("id" to sceneId, "times" to emptyList<String>()))
        // For You and Similar Scenes read the device's scene index: the play counts now.
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Main) { de.letzgo.stashy.data.tools.AITagSuggestions.noteLocalPlay(sceneId) }
        return data["sceneAddPlay"].obj?.get("count")?.jsonPrimitive?.content?.toDoubleOrNull()?.toInt()
    }

    /** iOS: `mutateSceneOCounter` — returns the new count. */
    suspend fun mutateOCounter(sceneId: String, mutation: OCounterMutation): Int? = when (mutation) {
        OCounterMutation.Increment -> try {
            GraphQL.named("sceneIncrementO", vars("id" to sceneId))["sceneIncrementO"]?.jsonPrimitive?.intOrNull
        } catch (e: GraphQLError) {
            if (e is GraphQLError.Network || e is GraphQLError.Unauthorized) throw e
            // Stash ≥ 0.31 dropped `sceneIncrementO`; `sceneAddO` (no times = now) is its successor.
            historyCount("sceneAddO", sceneId)
        }
        OCounterMutation.Decrement -> try {
            GraphQL.data(SceneQueries.oCounterChange("sceneDecrementO"), vars("id" to sceneId))["sceneDecrementO"]?.jsonPrimitive?.intOrNull
        } catch (e: GraphQLError) {
            if (e is GraphQLError.Network || e is GraphQLError.Unauthorized) throw e
            // Successor of `sceneDecrementO`: removes the most recent O entry.
            historyCount("sceneDeleteO", sceneId)
        }
        OCounterMutation.Reset -> GraphQL.data(SceneQueries.oCounterChange("sceneResetO"), vars("id" to sceneId))["sceneResetO"]?.jsonPrimitive?.intOrNull
    }

    private suspend fun historyCount(field: String, sceneId: String): Int? =
        GraphQL.data("mutation OHistory(\$id: ID!) { $field(id: \$id) { count } }", vars("id" to sceneId))[field].obj?.get("count")?.jsonPrimitive?.intOrNull

    suspend fun updateRating(sceneId: String, rating100: Int?) {
        GraphQL.data(SceneQueries.sceneUpdateRating, input("id" to sceneId, "rating100" to rating100))
    }

    suspend fun updateOrganized(sceneId: String, organized: Boolean) {
        GraphQL.data(SceneQueries.sceneUpdateOrganized, input("id" to sceneId, "organized" to organized))
    }

    /** [code]: the new studio code (`""` clears it); null leaves it untouched. */
    suspend fun updateTitleAndDetails(sceneId: String, title: String?, details: String?, code: String? = null) {
        val fields = listOfNotNull("id" to sceneId, "title" to title, "details" to details, code?.let { "code" to it })
        GraphQL.data(SceneQueries.sceneUpdateTitleDetails, input(*fields.toTypedArray()))
    }

    /** iOS: `SceneProductionDate.isValid` — Stash stores a partial date with its precision. */
    fun isValidProductionDate(text: String) = text.isEmpty() || Regex("""\d{4}(-\d{2}(-\d{2})?)?""").matches(text)

    /** iOS: `SceneProductionDate.fetch`. Kept out of the scene queries: older servers reject the field. */
    suspend fun productionDate(sceneId: String): String? {
        if (!ServerCapabilities.supports032) return null
        return GraphQL.data(SceneQueries.findProductionDate, vars("id" to sceneId))["findScene"].obj?.get("production_date").stringOrNull
    }

    /** iOS: `SceneProductionDate.update`. An empty [date] clears the field. */
    suspend fun updateProductionDate(sceneId: String, date: String) {
        GraphQL.data(SceneQueries.sceneUpdateProductionDate, input("id" to sceneId, "production_date" to date.ifEmpty { null }))
    }

    suspend fun updatePerformers(sceneId: String, ids: List<String>) {
        GraphQL.data(SceneQueries.sceneUpdatePerformers, input("id" to sceneId, "performer_ids" to ids))
    }

    suspend fun updateStudio(sceneId: String, studioId: String?) {
        GraphQL.data(SceneQueries.sceneUpdateStudio, input("id" to sceneId, "studio_id" to studioId))
    }

    suspend fun updateTags(sceneId: String, ids: List<String>) {
        GraphQL.data(SceneQueries.sceneUpdateTags, input("id" to sceneId, "tag_ids" to ids))
    }

    suspend fun updateGroups(sceneId: String, ids: List<String>) {
        GraphQL.data(SceneQueries.sceneUpdateGroups, input("id" to sceneId, "groups" to ids.map { mapOf("group_id" to it) }))
    }

    suspend fun updateGalleries(sceneId: String, ids: List<String>) {
        GraphQL.data(SceneQueries.sceneUpdateGalleries, input("id" to sceneId, "gallery_ids" to ids))
    }

    /** iOS: `setSceneCoverImage` — `image` is a `data:image/jpeg;base64,…` URL. */
    suspend fun setCoverImage(sceneId: String, image: String) {
        GraphQL.data(SceneQueries.sceneUpdateCoverImage, input("id" to sceneId, "cover_image" to image))
    }

    /** iOS: `setTagImage` (Use frame as tag image). */
    suspend fun setTagImage(tagId: String, image: String) {
        GraphQL.data(SceneQueries.tagUpdateImage, input("id" to tagId, "image" to image))
    }

    /** iOS: `createSceneMarker` — returns the created marker. */
    suspend fun createMarker(sceneId: String, title: String, seconds: Double, endSeconds: Double?, primaryTagId: String): SceneMarker {
        val fields = mutableMapOf<String, Any?>("scene_id" to sceneId, "title" to title, "seconds" to seconds, "primary_tag_id" to primaryTagId)
        if (endSeconds != null) fields["end_seconds"] = endSeconds
        val data = GraphQL.data(SceneQueries.sceneMarkerCreate, vars("input" to fields))
        return GraphQL.decode(SceneMarker.serializer(), data["sceneMarkerCreate"] ?: throw GraphQLError.Query(tr(R.string.error_marker_not_created)))
    }

    suspend fun updateMarker(markerId: String, title: String?, seconds: Double?, endSeconds: Double?, primaryTagId: String?) {
        val fields = mutableMapOf<String, Any?>("id" to markerId)
        title?.let { fields["title"] = it }
        seconds?.let { fields["seconds"] = it }
        fields["end_seconds"] = endSeconds
        primaryTagId?.let { fields["primary_tag_id"] = it }
        GraphQL.data(SceneQueries.sceneMarkerUpdate, vars("input" to fields))
    }

    /**
     * "Edit Marker": saves the times, tag and title, and posts [LibraryEvent.SceneMarkerUpdated].
     * A null [endSeconds] clears the end. Stash drops the marker's old still and preview itself
     * when the times changed.
     */
    suspend fun editMarker(marker: SceneMarker, sceneId: String?, title: String, seconds: Double, endSeconds: Double?, tag: IdName): SceneMarker {
        updateMarker(marker.id, title, seconds, endSeconds, tag.id)
        val updated = marker.copy(title = title, seconds = seconds, endSeconds = endSeconds, primaryTag = tag)
        LibraryEvents.post(LibraryEvent.SceneMarkerUpdated(updated, sceneId ?: marker.scene?.id, marker.seconds))
        return updated
    }

    /** iOS: `deleteSceneMarker` — only the marker goes, the scene stays. Posts [LibraryEvent.SceneMarkerDeleted]. */
    suspend fun deleteMarker(marker: SceneMarker, sceneId: String? = null) {
        val data = GraphQL.data(SceneQueries.sceneMarkerDestroy, vars("id" to marker.id))
        if (data["sceneMarkerDestroy"]?.toString() == "false") throw GraphQLError.Query(tr(R.string.error_delete_marker))
        LibraryEvents.post(LibraryEvent.SceneMarkerDeleted(marker.id, sceneId ?: marker.scene?.id, marker.seconds))
        LibraryEvents.post(LibraryEvent.StatsChanged)
    }

    /** iOS: `deleteSceneWithFiles` — `sceneDestroy`, then `deleteFiles` for every file id. */
    suspend fun deleteSceneWithFiles(scene: Scene) {
        GraphQL.named("sceneDestroy", vars("input" to mapOf("id" to scene.id)))
        val fileIds = scene.files?.mapNotNull { it.id }.orEmpty()
        if (fileIds.isNotEmpty()) GraphQL.data(SceneQueries.deleteFiles, vars("ids" to fileIds))
    }

    /** iOS: `triggerGenerateReturningJobId` — only the enabled flags plus the scope.
     *  Stash reads an empty `sceneIDs` as the whole library, so no scene starts nothing. */
    suspend fun generate(flags: Map<String, Boolean>, sceneIds: List<String>): String? {
        val ids = sceneIds.filter { it.isNotBlank() }
        if (ids.isEmpty()) throw ServerTaskScope.Failure.EmptySelection()
        val input = flags.filterValues { it }.toMutableMap<String, Any?>()
        input["sceneIDs"] = ids
        return GraphQL.named("metadataGenerate", vars("input" to input))["metadataGenerate"].stringOrNull
    }

    /** Outlives the screen that asked: the Add Marker sheet is gone before these jobs finish. */
    private val backgroundScope = kotlinx.coroutines.CoroutineScope(kotlinx.coroutines.SupervisorJob() + kotlinx.coroutines.Dispatchers.IO)

    /**
     * iOS: the Add Marker completion — video + animated preview for the new marker (no overwrite,
     * so only it is rendered), then the screenshot at its start time (Stash has no marker image
     * upload; scoped by scene so Stash writes `generated/markers/<hash>/`). [onScreenshotReady]
     * runs on the main thread once Stash really serves the still: a job that is still queued,
     * timed out or ended without a picture must not swap the captured frame for the "pending"
     * placeholder. Gives up after [STILL_WAIT_MS]; the frame then stays.
     */
    fun generateForNewMarker(marker: SceneMarker, sceneId: String, onScreenshotReady: () -> Unit) {
        val serverId = ServerConfigManager.activeConfig?.id
        backgroundScope.launch { runCatching { generateMarkerPreviews(sceneId) } }
        backgroundScope.launch {
            val jobId = runCatching { generateMarkerScreenshots(sceneId) }.getOrNull()
            if (!jobId.isNullOrEmpty()) waitForJob(jobId, 120)
            val deadline = android.os.SystemClock.elapsedRealtime() + STILL_WAIT_MS
            var attempt = 0
            while (true) {
                // Another server is active: its marker with this id is a different one.
                if (ServerConfigManager.activeConfig?.id == serverId && MarkerFrames.stillExists(marker)) break
                if (android.os.SystemClock.elapsedRealtime() > deadline) return@launch
                kotlinx.coroutines.delay(MarkerFrames.retryDelayMs(attempt++))
            }
            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.Main) { onScreenshotReady() }
        }
    }

    private const val STILL_WAIT_MS = 30 * 60_000L

    suspend fun generateMarkerScreenshots(sceneId: String) = generate(mapOf("markerScreenshots" to true, "overwrite" to true), listOf(sceneId))
    suspend fun generateMarkerPreviews(sceneId: String) = generate(mapOf("markers" to true, "markerImagePreviews" to true), listOf(sceneId))

    suspend fun findJob(id: String): StashJob? {
        val job = GraphQL.named("findJob", vars("input" to mapOf("id" to id)))["findJob"].obj ?: return null
        return StashJob(job["id"].stringOrNull ?: id, job["status"].stringOrNull ?: "", job["description"].stringOrNull, job["error"].stringOrNull)
    }

    /** iOS: `waitForJob` — `(success, message)`; a job that vanished after it was seen counts as finished. */
    suspend fun waitForJob(id: String, timeoutSeconds: Int = 180, finishedText: String = tr(R.string.action_identify_finished)): Pair<Boolean, String> {
        val deadline = System.currentTimeMillis() + timeoutSeconds * 1000L
        var sawJob = false
        while (true) {
            val job = runCatching { findJob(id) }.getOrNull()
            if (job != null) {
                sawJob = true
                when (job.status.uppercase()) {
                    "FINISHED" -> return true to (job.description ?: finishedText)
                    "FAILED" -> return false to (job.error ?: tr(R.string.error_identify))
                    "CANCELLED" -> return false to tr(R.string.action_identify_was_cancelled)
                }
                if (System.currentTimeMillis() > deadline) return false to tr(R.string.action_identify_timed_out)
            } else {
                if (sawJob) return true to finishedText
                if (System.currentTimeMillis() > deadline) return false to tr(R.string.action_identify_job_not_found)
            }
            delay(1000)
        }
    }

    /**
     * iOS: `triggerIdentify(sceneIDs:)` — the server's saved Identify setup, else Stash's own
     * dialog defaults (first stash-box plus the built-in Auto Tag scraper, so it also runs
     * without a stash-box). Returns `(message, jobId)`; throws with the iOS message on failure.
     */
    suspend fun identify(sceneIds: List<String>): Pair<String, String?> {
        val config = GraphQL.named(IdentifySelectionStore.configurationQuery)["configuration"].obj
            ?: throw GraphQLError.Query(tr(R.string.error_start_identify_please_check_your))
        val boxes = config["general"].obj?.get("stashBoxes").arr.orEmpty().mapNotNull { it.obj }
        fun boxName(endpoint: String) = boxes.firstOrNull { it["endpoint"].stringOrNull == endpoint }?.get("name").stringOrNull?.ifEmpty { null } ?: endpoint
        fun scraperName(id: String) = if (id == StashIdentifyAutoTag.SCRAPER_ID) StashIdentifyAutoTag.NAME else id
        val identifyDefaults = config["defaults"].obj?.get("identify").obj
        val defaultSources = identifyDefaults?.get("sources").arr.orEmpty().mapNotNull { it.obj }
        val names = mutableListOf<String>()
        val sources = mutableListOf<Map<String, Any?>>()
        defaultSources.forEach { src ->
            // A stash-box or a scraper (the web UI's Identify can use both).
            val ref = src["source"].obj
            val endpoint = ref?.get("stash_box_endpoint").stringOrNull
            val scraper = ref?.get("scraper_id").stringOrNull
            val source = when {
                endpoint != null -> mapOf("stash_box_endpoint" to endpoint).also { names += boxName(endpoint) }
                scraper != null -> mapOf("scraper_id" to scraper).also { names += scraperName(scraper) }
                else -> return@forEach
            }
            val entry = mutableMapOf<String, Any?>("source" to source)
            src["options"].obj?.let { entry["options"] = identifyOptions(it) }
            sources += entry
        }
        if (sources.isEmpty()) {
            // Stash's defaults: the first stash-box, then Auto Tag with its own options.
            boxes.firstOrNull()?.get("endpoint").stringOrNull?.let { endpoint ->
                sources += mapOf("source" to mapOf("stash_box_endpoint" to endpoint))
                names += boxName(endpoint)
            }
            sources += mapOf(
                "source" to mapOf("scraper_id" to StashIdentifyAutoTag.SCRAPER_ID),
                "options" to mapOf("setOrganized" to false, "skipMultipleMatches" to true, "skipSingleNamePerformers" to true),
            )
            names += StashIdentifyAutoTag.NAME
        }
        val options: Any = identifyDefaults?.get("options").obj?.let { identifyOptions(it) } ?: mapOf(
            "fieldOptions" to listOf(
                mapOf("field" to "title", "strategy" to "OVERWRITE"),
                mapOf("field" to "studio", "strategy" to "MERGE", "createMissing" to true),
                mapOf("field" to "performers", "strategy" to "MERGE", "createMissing" to true),
                mapOf("field" to "tags", "strategy" to "MERGE", "createMissing" to true),
            ),
            // No performerGenders / includeMalePerformers: every performer, as in Stash's dialog.
            "setCoverImage" to true, "setOrganized" to false,
            "skipMultipleMatches" to true, "skipSingleNamePerformers" to true,
        )
        val input = mapOf("sources" to sources, "options" to options, "sceneIDs" to sceneIds)
        val jobId = GraphQL.named("metadataIdentify", vars("input" to input))["metadataIdentify"].stringOrNull
        val joined = names.joinToString(", ")
        val message = if (sceneIds.size == 1) tr(R.string.hint_identify_started_for_this_scene, joined) else tr(R.string.action_identify_started_using_arg, joined)
        return message to jobId?.takeIf { it.isNotEmpty() }
    }

    /** iOS: `identifyOptionsDict` — nulls dropped, `performerGenders` wins over `includeMalePerformers`. */
    private fun identifyOptions(o: JsonObject): Map<String, Any?> {
        val dict = mutableMapOf<String, Any?>()
        o["fieldOptions"].arr?.let { list ->
            dict["fieldOptions"] = list.mapNotNull { it.obj }.map { f ->
                buildMap<String, Any?> {
                    put("field", f["field"].stringOrNull); put("strategy", f["strategy"].stringOrNull)
                    f["createMissing"].stringOrNull?.toBooleanStrictOrNull()?.let { put("createMissing", it) }
                }
            }
        }
        fun bool(k: String) = o[k].stringOrNull?.toBooleanStrictOrNull()
        bool("setCoverImage")?.let { dict["setCoverImage"] = it }
        bool("setOrganized")?.let { dict["setOrganized"] = it }
        val genders = o["performerGenders"].arr?.mapNotNull { it.stringOrNull }
        // Only what is set: unset means Stash's default (every performer), never `false`.
        if (!genders.isNullOrEmpty()) dict["performerGenders"] = genders else bool("includeMalePerformers")?.let { dict["includeMalePerformers"] = it }
        bool("skipMultipleMatches")?.let { dict["skipMultipleMatches"] = it }
        o["skipMultipleMatchTag"].stringOrNull?.let { dict["skipMultipleMatchTag"] = it }
        bool("skipSingleNamePerformers")?.let { dict["skipSingleNamePerformers"] = it }
        o["skipSingleNamePerformerTag"].stringOrNull?.let { dict["skipSingleNamePerformerTag"] = it }
        return dict
    }

    // MARK: - Pickers (edit sheets)

    /** iOS: `fetchAllTags(for:)` — the 1000 tags used most on the kind [context] edits. */
    suspend fun allTags(context: TagCountContext): List<Tag> =
        // `group_count` stays out of `TagFields` like on iOS, so this list has its own query.
        if (context == TagCountContext.Groups) {
            val data = GraphQL.data("query GroupTagPicker { findTags(filter: { per_page: 1000, sort: \"groups_count\", direction: DESC }) { tags { id name group_count } } }")
            val tags = (data["findTags"] as? JsonObject)?.get("tags") as? JsonArray
            tags.orEmpty().map { GraphQL.decode(Tag.serializer(), it) }
        } else findPage("findTags", "findTags", "tags", Tag.serializer(), FindFilter(1, 1000, sort = context.sortField), "tag_filter", JsonObject(emptyMap())).items

    /** Every tag in name order, with `parents` and `child_count` (the parent tag picker). */
    suspend fun allTagsByName(): List<Tag> =
        findPage("findTags", "findTags", "tags", Tag.serializer(), FindFilter(1, -1, sort = "name", direction = "ASC"), "tag_filter", JsonObject(emptyMap())).items

    /** iOS: `fetchAllPerformers`. */
    suspend fun allPerformers(): List<Performer> =
        findPage("findPerformers", "findPerformers", "performers", Performer.serializer(), FindFilter(1, 1000, sort = "scenes_count"), "performer_filter", JsonObject(emptyMap())).items

    /**
     * One page of performers for an add picker: the most used ones without [query], else the
     * server's `findPerformers(q:)` hits (name, alias, disambiguation).
     */
    suspend fun findPerformers(query: String?, limit: Int = 40): List<Performer> {
        val term = query?.trim()?.takeIf { it.isNotEmpty() }
        val filter = if (term == null) FindFilter(1, limit, sort = "scenes_count") else FindFilter(1, limit, sort = null, q = term)
        return findPage("findPerformers", "findPerformers", "performers", Performer.serializer(), filter, "performer_filter", JsonObject(emptyMap())).items
    }

    /** iOS: `fetchAllStudios`. */
    suspend fun allStudios(): List<Studio> =
        findPage("findStudios", "findStudios", "studios", Studio.serializer(), FindFilter(1, 1000, sort = "scenes_count"), "studio_filter", JsonObject(emptyMap())).items

    /** Every studio in name order (the parent studio picker). */
    suspend fun allStudiosByName(): List<Studio> =
        findPage("findStudios", "findStudios", "studios", Studio.serializer(), FindFilter(1, -1, sort = "name", direction = "ASC"), "studio_filter", JsonObject(emptyMap())).items

    /** iOS: `fetchAllGroupsForScene` (all, by name). */
    suspend fun allGroups(): List<StashGroup> {
        val data = GraphQL.data(SceneQueries.findGroupsForScene, vars("filter" to mapOf("per_page" to -1, "sort" to "name", "direction" to "ASC")))
        return GraphQL.decode(ListSerializer(StashGroup.serializer()), data["findGroups"].obj?.get("groups") ?: JsonArray(emptyList()))
    }

    /** iOS: `fetchGalleriesForSceneEdit` — galleries of these performers, or all when empty. */
    suspend fun galleriesForEdit(performerIds: List<String>): List<Gallery> {
        val pairs = mutableListOf<Pair<String, Any?>>("filter" to mapOf("per_page" to -1, "sort" to "title", "direction" to "ASC"))
        if (performerIds.isNotEmpty()) pairs += "gallery_filter" to mapOf("performers" to mapOf("value" to performerIds, "modifier" to "INCLUDES"))
        val data = GraphQL.data(SceneQueries.findGalleriesForScene, vars(*pairs.toTypedArray()))
        return GraphQL.decode(ListSerializer(Gallery.serializer()), data["findGalleries"].obj?.get("galleries") ?: JsonArray(emptyList()))
    }

    /** iOS: `fetchGalleryPreviewImages` — first [limit] images by path. */
    suspend fun galleryPreviewImages(galleryId: String, limit: Int = 40): List<StashImage> =
        findPage(
            "findImages", "findImages", "images", StashImage.serializer(),
            FindFilter(1, limit, sort = "path", direction = "ASC"), "image_filter",
            buildJsonObject { put("galleries", vars("value" to listOf(galleryId), "modifier" to "INCLUDES")) },
        ).items

    suspend fun createPerformer(name: String): Performer =
        GraphQL.decode(Performer.serializer(), GraphQL.data(SceneQueries.performerCreate, input("name" to name))["performerCreate"] ?: JsonNull)
            .also { LibraryEvents.post(LibraryEvent.StatsChanged) }

    suspend fun createStudio(name: String): Studio =
        GraphQL.decode(Studio.serializer(), GraphQL.data(SceneQueries.studioCreate, input("name" to name))["studioCreate"] ?: JsonNull)
            .also { LibraryEvents.post(LibraryEvent.StatsChanged) }

    suspend fun createGroup(name: String): StashGroup =
        GraphQL.decode(StashGroup.serializer(), GraphQL.data(SceneQueries.groupCreate, input("name" to name))["groupCreate"] ?: JsonNull)
            .also { LibraryEvents.post(LibraryEvent.StatsChanged) }

    suspend fun createTag(name: String): Tag =
        GraphQL.decode(Tag.serializer(), GraphQL.data(SceneQueries.tagCreate, input("name" to name))["tagCreate"] ?: JsonNull)
            .also { LibraryEvents.post(LibraryEvent.StatsChanged) }
}
