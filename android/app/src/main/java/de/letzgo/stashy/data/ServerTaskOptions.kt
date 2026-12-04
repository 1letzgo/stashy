package de.letzgo.stashy.data

import androidx.annotation.StringRes
import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject

/**
 * iOS: `ServerTaskOptions.swift` — which options Scan, Generate and Auto Tag offer, the server's
 * task defaults, the selection remembered per server, and the one input each Start sends.
 * Identify runs the server's saved setup and has no options of its own.
 */
enum class ServerTaskKind(val raw: String, val mutation: String, @StringRes private val titleRes: Int) {
    Scan("scan", "metadataScan", R.string.action_scan),
    Generate("generate", "metadataGenerate", R.string.action_generate),
    AutoTag("autoTag", "metadataAutoTag", R.string.auto_tag);

    /** Read on use: a constant must not freeze its text at class load. */
    val title: String get() = tr(titleRes)

    /** Scan runs (finds new files) with nothing ticked; the other two would be an empty job. */
    val needsSelection: Boolean get() = this != Scan

    val groups: List<ServerTaskOptionGroup>
        get() {
            val all = when (this) {
                Scan -> listOf(
                    ServerTaskOptionGroup("scenes", R.string.scenes, R.string.hint_scan_generates_for_found_files, listOf(
                        ServerTaskOption("scanGenerateCovers", R.string.covers, R.string.hint_option_covers),
                        ServerTaskOption("scanGeneratePreviews", R.string.video_previews, R.string.hint_option_video_previews),
                        ServerTaskOption("scanGenerateImagePreviews", R.string.animated_image_previews, R.string.hint_option_animated_image_previews, requires = "scanGeneratePreviews"),
                        ServerTaskOption("scanGenerateSprites", R.string.scrubber_sprites, R.string.hint_option_scrubber_sprites),
                        ServerTaskOption("scanGeneratePhashes", R.string.video_perceptual_hashes, R.string.hint_option_video_phashes),
                    )),
                    ServerTaskOptionGroup("images", R.string.images, null, listOf(
                        ServerTaskOption("scanGenerateThumbnails", R.string.image_thumbnails, R.string.hint_option_image_thumbnails),
                        ServerTaskOption("scanGenerateClipPreviews", R.string.image_clip_previews, R.string.hint_option_image_clip_previews),
                        ServerTaskOption("scanGenerateImagePhashes", R.string.image_perceptual_hashes, R.string.hint_option_image_phashes, needsStash031 = true),
                    )),
                    ServerTaskOptionGroup("options", R.string.options, null, listOf(
                        ServerTaskOption("rescan", R.string.rescan, R.string.hint_option_rescan, isModifier = true),
                    )),
                )
                Generate -> listOf(
                    ServerTaskOptionGroup("scenes", R.string.scenes, null, listOf(
                        ServerTaskOption("covers", R.string.covers, R.string.hint_option_covers),
                        ServerTaskOption("previews", R.string.video_previews, R.string.hint_option_video_previews),
                        // Stash renders these only inside the video preview task: alone they are a
                        // job that does nothing. Turning them on turns the previews on.
                        ServerTaskOption("imagePreviews", R.string.animated_image_previews, R.string.hint_option_animated_image_previews, requires = "previews"),
                        ServerTaskOption("sprites", R.string.scrubber_sprites, R.string.hint_option_scrubber_sprites),
                        ServerTaskOption("phashes", R.string.video_perceptual_hashes, R.string.hint_option_video_phashes),
                        ServerTaskOption("transcodes", R.string.transcodes, R.string.hint_option_transcodes),
                        ServerTaskOption("interactiveHeatmapsSpeeds", R.string.interactive_heatmaps_and_speeds, R.string.hint_option_heatmaps),
                    )),
                    ServerTaskOptionGroup("markers", R.string.markers, null, listOf(
                        ServerTaskOption("markers", R.string.marker_previews, R.string.hint_option_marker_previews),
                        ServerTaskOption("markerImagePreviews", R.string.marker_animated_image_previews, R.string.hint_option_marker_animated_image_previews),
                        ServerTaskOption("markerScreenshots", R.string.marker_screenshots, R.string.hint_option_marker_screenshots),
                    )),
                    ServerTaskOptionGroup("images", R.string.images, null, listOf(
                        ServerTaskOption("imageThumbnails", R.string.image_thumbnails, R.string.hint_option_image_thumbnails),
                        ServerTaskOption("clipPreviews", R.string.image_clip_previews, R.string.hint_option_image_clip_previews),
                        // Image phashes arrived with Stash 0.31; older servers reject the whole job.
                        ServerTaskOption("imagePhashes", R.string.image_perceptual_hashes, R.string.hint_option_image_phashes, needsStash031 = true),
                    )),
                    ServerTaskOptionGroup("options", R.string.options, null, listOf(
                        ServerTaskOption("overwrite", R.string.overwrite_existing_files, R.string.hint_option_overwrite, isModifier = true),
                    )),
                )
                AutoTag -> listOf(
                    ServerTaskOptionGroup("autoTag", R.string.auto_tag, R.string.hint_auto_tag_matches_paths, listOf(
                        ServerTaskOption("performers", R.string.performers, R.string.hint_auto_tag_performers),
                        ServerTaskOption("studios", R.string.studios, R.string.hint_auto_tag_studios),
                        ServerTaskOption("tags", R.string.tags, R.string.hint_auto_tag_tags),
                    )),
                )
            }
            // Options the server is too old for are left out, so they can never be sent.
            return all.mapNotNull { g -> g.options.filter { it.isAvailable }.takeIf { it.isNotEmpty() }?.let { g.copy(options = it) } }
        }

    val options: List<ServerTaskOption> get() = groups.flatMap { it.options }

    /** Used when the server has nothing saved: the web UI's first choice (Scan: none). */
    val fallbackSelection: Map<String, Boolean>
        get() = when (this) {
            Scan -> emptyMap()
            Generate -> mapOf("covers" to true, "sprites" to true, "phashes" to true, "previews" to true, "markers" to true)
            AutoTag -> mapOf("performers" to true, "studios" to true, "tags" to true)
        }

    fun canStart(selection: Map<String, Boolean>): Boolean =
        !needsSelection || options.any { !it.isModifier && selection[it.key] == true }

    /** A toggle with its coupling: an option rendered inside another one turns that one on, and
     *  turning the other one off turns it off. */
    fun toggled(selection: Map<String, Boolean>, key: String, isOn: Boolean): Map<String, Boolean> {
        val next = selection.toMutableMap()
        next[key] = isOn
        val all = options
        if (isOn) all.firstOrNull { it.key == key }?.requires?.let { next[it] = true }
        else all.filter { it.requires == key }.forEach { next[it.key] = false }
        return next
    }

    /** The one mutation input for [selection]: only ticked options the server knows. */
    fun input(selection: Map<String, Boolean>): Map<String, Any> {
        val input = linkedMapOf<String, Any>()
        val all = options
        for (o in all) if (selection[o.key] == true) input[o.key] = if (this == AutoTag) listOf("*") else true
        // Same rule as the toggles, for a selection stored before the rule existed.
        for (o in all) if (o.requires != null && o.key in input) input[o.requires] = true
        return input
    }
}

data class ServerTaskOptionGroup(val id: String, @StringRes val titleRes: Int, @StringRes val footerRes: Int?, val options: List<ServerTaskOption>)

data class ServerTaskOption(
    /** The field of the task's GraphQL input. */
    val key: String,
    @StringRes val titleRes: Int,
    @StringRes val hintRes: Int,
    /** Another option this one only renders inside of. */
    val requires: String? = null,
    val needsStash031: Boolean = false,
    /** Changes how the task runs (rescan, overwrite) but is no work of its own. */
    val isModifier: Boolean = false,
) {
    val isAvailable: Boolean get() = !needsStash031 || ServerCapabilities.supports031
}

/** iOS `ServerTaskOptionsStore`. */
object ServerTaskOptionsStore {
    /** `server_task_options_<task>_<serverID>`, a JSON object of booleans; device-local, what
     *  was last chosen here (Android has no settings sync; same key as iOS). */
    const val KEY_PREFIX = "server_task_options_"

    private fun key(kind: ServerTaskKind): String? =
        ServerConfigManager.activeConfig?.id?.let { "$KEY_PREFIX${kind.raw}_$it" }

    fun saved(kind: ServerTaskKind): Map<String, Boolean>? {
        val text = key(kind)?.let { Prefs.string(it) } ?: return null
        return runCatching {
            Json.parseToJsonElement(text).jsonObject.mapNotNull { (k, v) -> (v as? JsonPrimitive)?.booleanOrNull?.let { k to it } }.toMap()
        }.getOrNull()
    }

    fun save(kind: ServerTaskKind, selection: Map<String, Boolean>) {
        val key = key(kind) ?: return
        Prefs.setString(key, buildJsonObject { selection.filterValues { it }.forEach { (k, v) -> put(k, JsonPrimitive(v)) } }.toString())
    }

    fun clear(kind: ServerTaskKind) { key(kind)?.let { Prefs.remove(it) } }

    /** What the server starts each task with: `ui.taskDefaults.<task>` (what the web UI last
     *  used), else `configuration.defaults.<task>`, else the fallback. Null when unreachable. */
    suspend fun fetchServerDefaults(): Map<ServerTaskKind, Map<String, Boolean>>? {
        val config = runCatching { GraphQL.named("configurationTaskDefaults")["configuration"].obj }.getOrNull() ?: return null
        val fromUI = config["ui"].obj?.get("taskDefaults").obj
        val fromDefaults = config["defaults"].obj
        return ServerTaskKind.entries.associateWith { kind ->
            val keys = kind.options.map { it.key }.toSet()
            fun flags(raw: JsonElement?): Map<String, Boolean> = raw.obj?.filterKeys { it in keys }?.mapNotNull { (k, v) ->
                when (kind) {
                    // Auto Tag stores id lists: `["*"]` for all, empty or missing for none.
                    ServerTaskKind.AutoTag -> k to ((v as? JsonArray)?.isNotEmpty() == true)
                    else -> (v as? JsonPrimitive)?.booleanOrNull?.let { k to it }
                }
            }?.toMap().orEmpty()
            val ui = flags(fromUI?.get(kind.raw))
            val saved = ui.ifEmpty { flags(fromDefaults?.get(kind.raw)) }
            // Nothing ticked on the server = never chosen there (Scan keeps a plain scan).
            if (kind == ServerTaskKind.Scan || kind.canStart(saved)) saved else kind.fallbackSelection
        }
    }

    /** Remembered selection, else the server's defaults, else the fallback. */
    suspend fun resolvedSelection(kind: ServerTaskKind): Map<String, Boolean> =
        saved(kind) ?: fetchServerDefaults()?.get(kind) ?: kind.fallbackSelection
}
