package de.letzgo.stashy.data

import androidx.annotation.StringRes
import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonObject

/**
 * iOS: `ServerTaskOptions.swift` — which options Scan, Generate and Auto Tag offer, the server's
 * task defaults, the selection remembered per server, the one input each Start sends, and what
 * Scan and Generate run on ([ServerTaskScope]).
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

    /** The options that do something in [scope]: a scene has no images of its own. */
    fun groups(scope: ServerTaskScope): List<ServerTaskOptionGroup> =
        if (scope is ServerTaskScope.OneScene) groups.filter { it.id != "images" } else groups

    /** [selection] without what [scope] has no use for. */
    fun selection(selection: Map<String, Boolean>, scope: ServerTaskScope): Map<String, Boolean> {
        val keys = groups(scope).flatMap { it.options }.map { it.key }.toSet()
        return selection.filterKeys { it in keys }
    }

    /** Used when the server has nothing saved for the task: the web UI's own first choice
     *  (`getDefaultScanOptions`, `getDefaultGenerateOptions` and the Auto Tag state in Stash's
     *  `LibraryTasks.tsx`). */
    val fallbackSelection: Map<String, Boolean>
        get() = when (this) {
            Scan -> mapOf("scanGenerateCovers" to true)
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

// region Scope

/**
 * iOS `ServerPath`: a folder or file path as the server reports it, compared part by part:
 * `/data/movies2` is not inside `/data/movies`. Unicode is compared canonically (NFC), like
 * Stash's own NFC / NFD check; [raw] is what gets sent.
 */
class ServerPath(val raw: String) {
    /** `C:\…` or `\\server\…`. On Linux and macOS a backslash is a legal part of a name. */
    private val isWindows = raw.startsWith("\\\\") || (raw.length >= 2 && raw[1] == ':' && (raw[0] in 'a'..'z' || raw[0] in 'A'..'Z'))
    private val isAbsolute = isWindows || raw.startsWith("/")
    private val parts: List<String> = raw.split(*if (isWindows) charArrayOf('/', '\\') else charArrayOf('/')).filter { it.isNotEmpty() && it != "." }
    private val compared = parts.map { java.text.Normalizer.normalize(it, java.text.Normalizer.Form.NFC) }
    private val isUsable = isAbsolute && ".." !in parts

    /** Last part, the whole path for a root. */
    val name: String get() = parts.lastOrNull() ?: raw

    /** This path is [folder] or lies inside it. */
    fun isInside(folder: ServerPath): Boolean {
        if (!isUsable || !folder.isUsable || isWindows != folder.isWindows || compared.size < folder.compared.size) return false
        // Windows ignores the case of a path.
        return folder.compared.indices.all { compared[it].equals(folder.compared[it], ignoreCase = isWindows) }
    }
}

/**
 * iOS `ServerTaskScope`: what a task runs on. A chosen scope never turns into the whole
 * library: Stash reads empty `paths` / `sceneIDs` as "everything", and Generate drops folders
 * outside the library and then runs on everything too. So [addTo] checks first and throws
 * instead of sending.
 */
sealed interface ServerTaskScope {
    data object Library : ServerTaskScope
    data class Folders(val folders: List<String>) : ServerTaskScope
    /** One scene for Generate, which goes by its id. */
    data class OneScene(val id: String, val title: String) : ServerTaskScope
    /** One scene for Scan, which goes by the paths of its files. */
    data class Files(val files: List<String>) : ServerTaskScope
    /** One performer, Auto Tag only (the performer page). */
    data class OnePerformer(val id: String) : ServerTaskScope

    sealed class Failure : Exception() {
        class EmptySelection : Failure()
        class SceneHasNoFile : Failure()
        class NeedsStash031 : Failure()
        class OutsideLibrary(val paths: List<String>) : Failure()
        /** The scope does not fit the task (nothing in the app asks for that). */
        class Unsupported : Failure()

        val text: String
            get() = when (this) {
                is EmptySelection -> tr(R.string.error_no_folder_selected)
                is SceneHasNoFile -> tr(R.string.error_scene_has_no_file)
                is NeedsStash031 -> tr(R.string.hint_generate_folders_needs_031)
                is OutsideLibrary -> tr(R.string.error_folders_outside_library_arg, paths.joinToString("\n"))
                is Unsupported -> tr(R.string.hint_server_did_not_start_task)
            }
    }

    /** Whether the library folders have to be known before the start. */
    val needsLibraryFolders: Boolean get() = this is Folders || this is Files

    /** [base] with this scope. [libraryFolders] are the server's, read right before the start. */
    fun addTo(base: Map<String, Any>, kind: ServerTaskKind, libraryFolders: List<String>, supports031: Boolean): Map<String, Any> = when (this) {
        Library -> base
        is OneScene -> {
            if (kind != ServerTaskKind.Generate) throw Failure.Unsupported()
            if (id.isBlank()) throw Failure.EmptySelection()
            base + ("sceneIDs" to listOf(id))
        }
        is Folders -> {
            if (kind == ServerTaskKind.AutoTag) throw Failure.Unsupported()
            // `GenerateMetadataInput.paths` came with 0.31; `ScanMetadataInput.paths` is older than
            // every supported server.
            if (kind == ServerTaskKind.Generate && !supports031) throw Failure.NeedsStash031()
            if (folders.isEmpty()) throw Failure.EmptySelection()
            base + ("paths" to checked(folders, libraryFolders))
        }
        is Files -> {
            // Generate would take a file path for a folder and find nothing.
            if (kind != ServerTaskKind.Scan) throw Failure.Unsupported()
            if (files.isEmpty()) throw Failure.SceneHasNoFile()
            base + ("paths" to checked(files, libraryFolders))
        }
        is OnePerformer -> {
            // Stash reads "*" as every performer and an empty list as the whole library, so only a
            // real id goes out, and nothing of [base] with it.
            if (kind != ServerTaskKind.AutoTag || id.isEmpty() || id.any { it !in '0'..'9' }) throw Failure.Unsupported()
            mapOf("performers" to listOf(id))
        }
    }

    companion object {
        private fun checked(paths: List<String>, libraryFolders: List<String>): List<String> {
            val roots = libraryFolders.map(::ServerPath)
            val outside = paths.filter { raw -> ServerPath(raw).let { path -> roots.none { path.isInside(it) } } }
            if (outside.isNotEmpty()) throw Failure.OutsideLibrary(outside)
            return paths
        }

        /** The selection after a tap on [folder]: a folder replaces the chosen ones inside it. */
        fun toggled(folders: List<String>, folder: String): List<String> {
            if (folder in folders) return folders - folder
            val added = ServerPath(folder)
            return folders.filterNot { ServerPath(it).isInside(added) } + folder
        }

        /** [folder] runs along because a folder above it is chosen. */
        fun isCovered(folder: String, folders: List<String>): Boolean {
            val path = ServerPath(folder)
            return folders.any { it != folder && path.isInside(ServerPath(it)) }
        }
    }
}

/** iOS `ServerFolders`: the server's folders, read through queries every supported server knows. */
object ServerFolders {
    private fun unreadable() = GraphQLError.Query(tr(R.string.unreadable_server_response))

    suspend fun libraryFolders(): List<String> {
        val stashes = GraphQL.named("libraryFolders")["configuration"].obj?.get("general").obj?.get("stashes").arr ?: throw unreadable()
        return stashes.mapNotNull { it.obj?.get("path").stringOrNull }.filter { it.isNotEmpty() }
    }

    suspend fun subFolders(folder: String): List<String> {
        val directory = GraphQL.named("directory", vars("path" to folder))["directory"].obj ?: throw unreadable()
        return inside(folder, directory["directories"].arr.orEmpty().mapNotNull { it.stringOrNull })
    }

    /** An unreadable folder is answered with its parent's folders: keep only what lies inside. */
    fun inside(folder: String, answer: List<String>): List<String> {
        val parent = ServerPath(folder)
        return answer.filter { raw -> ServerPath(raw).let { it.isInside(parent) && !parent.isInside(it) } }
    }

    /** The paths of a scene's files, as the server has them now. */
    suspend fun filePaths(sceneId: String): List<String> =
        GraphQL.named("findSceneFilePaths", vars("id" to sceneId))["findScene"].obj?.get("files").arr.orEmpty()
            .mapNotNull { it.obj?.get("path").stringOrNull }.filter { it.isNotEmpty() }

    /** "Ignore auto tag" of a performer, as the server has it now; null when the performer is gone. */
    suspend fun ignoresAutoTag(performerId: String): Boolean? {
        val performer = GraphQL.named("findPerformerIgnoreAutoTag", vars("id" to performerId))["findPerformer"].obj ?: return null
        return (performer["ignore_auto_tag"] as? JsonPrimitive)?.booleanOrNull ?: throw unreadable()
    }

    /** The server's own text when it sent one. */
    fun message(e: Exception): String =
        (e as? GraphQLError.Query)?.serverMessages?.joinToString("\n")?.ifEmpty { null } ?: e.message ?: tr(R.string.unreadable_server_response)
}

// endregion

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
            // Null when the server holds nothing for the task (Stash answers null until saved).
            fun flags(raw: JsonElement?): Map<String, Boolean>? = raw.obj?.filterKeys { it in keys }?.mapNotNull { (k, v) ->
                when (kind) {
                    // Auto Tag stores id lists: `["*"]` for all, empty or missing for none.
                    ServerTaskKind.AutoTag -> k to ((v as? JsonArray)?.isNotEmpty() == true)
                    else -> (v as? JsonPrimitive)?.booleanOrNull?.let { k to it }
                }
            }?.toMap()
            // Stash's web UI (`LibraryTasks.tsx`): what it last used, else the system defaults,
            // each taken as saved (all off included); only with neither its own first choice.
            flags(fromUI?.get(kind.raw)) ?: flags(fromDefaults?.get(kind.raw)) ?: kind.fallbackSelection
        }
    }
}

// region Identify

/** iOS `IdentifyField`: a scene field Identify can set, as Stash's Identify dialog lists them. */
data class IdentifyField(
    val key: String,
    @StringRes private val titleRes: Int,
    /** Studio, performers and tags: Stash can create what does not exist yet. */
    val canCreateMissing: Boolean = false,
    /** `production_date` arrived with Stash 0.32. */
    val needsStash032: Boolean = false,
) {
    val title: String get() = tr(titleRes)

    companion object {
        val all: List<IdentifyField>
            get() = listOf(
                IdentifyField("title", R.string.title),
                IdentifyField("code", R.string.scene_code),
                IdentifyField("date", R.string.date),
                IdentifyField("production_date", R.string.production_date, needsStash032 = true),
                IdentifyField("director", R.string.director),
                IdentifyField("details", R.string.details),
                IdentifyField("url", R.string.scene_urls),
                IdentifyField("studio", R.string.studio, canCreateMissing = true),
                IdentifyField("performers", R.string.performers, canCreateMissing = true),
                IdentifyField("tags", R.string.tags, canCreateMissing = true),
                IdentifyField("stash_ids", R.string.stash_ids),
            ).filter { !it.needsStash032 || ServerCapabilities.supports032 }
    }
}

/** Stash's `IdentifyFieldStrategy`. */
enum class IdentifyStrategy(val raw: String, @StringRes private val titleRes: Int) {
    Ignore("IGNORE", R.string.strategy_ignore),
    Merge("MERGE", R.string.action_merge),
    Overwrite("OVERWRITE", R.string.strategy_overwrite);

    val title: String get() = tr(titleRes)

    companion object {
        fun of(raw: String?): IdentifyStrategy? = entries.firstOrNull { it.raw == raw }
    }
}

/** iOS `IdentifySelection`: what the Identify page edits and the job sends. Same JSON as iOS. */
data class IdentifySelection(
    /** In the order they run; only the first source with a match is used. */
    val sources: List<Source>,
    val fields: Map<String, Field>,
    val setCoverImage: Boolean,
    val setOrganized: Boolean,
    val skipMultipleMatches: Boolean,
    val skipSingleNamePerformers: Boolean,
    /** Stash 0.31+. Null = every performer, also those without a gender. */
    val performerGenders: List<String>?,
    /** Before 0.31. */
    val includeMalePerformers: Boolean,
) {
    /** `box:<endpoint>` or `scraper:<id>`. */
    data class Source(val id: String, val on: Boolean)
    data class Field(val strategy: IdentifyStrategy, val createMissing: Boolean)

    /** A field without its own setting runs in Stash as Merge, creating nothing. */
    fun field(key: String): Field = fields[key] ?: Field(IdentifyStrategy.Merge, false)

    val hasSourceOn: Boolean get() = sources.any { it.on }

    fun toJson(): String = buildJsonObject {
        put("sources", JsonArray(sources.map { buildJsonObject { put("id", JsonPrimitive(it.id)); put("on", JsonPrimitive(it.on)) } }))
        put("fields", buildJsonObject {
            fields.forEach { (k, f) ->
                put(k, buildJsonObject { put("strategy", JsonPrimitive(f.strategy.raw)); put("createMissing", JsonPrimitive(f.createMissing)) })
            }
        })
        put("setCoverImage", JsonPrimitive(setCoverImage))
        put("setOrganized", JsonPrimitive(setOrganized))
        put("skipMultipleMatches", JsonPrimitive(skipMultipleMatches))
        put("skipSingleNamePerformers", JsonPrimitive(skipSingleNamePerformers))
        performerGenders?.let { g -> put("performerGenders", JsonArray(g.map { JsonPrimitive(it) })) }
        put("includeMalePerformers", JsonPrimitive(includeMalePerformers))
    }.toString()

    companion object {
        /** The order of Stash's web UI (`genderList` in `src/utils/gender.ts`), iOS `IdentifySelection.genderOrder`. */
        val allGenders = listOf("FEMALE", "MALE", "TRANSGENDER_FEMALE", "TRANSGENDER_MALE", "INTERSEX", "NON_BINARY")

        fun fromJson(text: String): IdentifySelection? = runCatching {
            val o = Json.parseToJsonElement(text).jsonObject
            fun flag(k: String) = (o[k] as? JsonPrimitive)?.booleanOrNull
            IdentifySelection(
                sources = o["sources"].arr.orEmpty().mapNotNull { it.obj }.mapNotNull { s ->
                    val id = s["id"].stringOrNull ?: return@mapNotNull null
                    Source(id, (s["on"] as? JsonPrimitive)?.booleanOrNull ?: false)
                },
                fields = o["fields"].obj.orEmpty().mapNotNull { (k, v) ->
                    val f = v.obj ?: return@mapNotNull null
                    val strategy = IdentifyStrategy.of(f["strategy"].stringOrNull) ?: return@mapNotNull null
                    k to Field(strategy, (f["createMissing"] as? JsonPrimitive)?.booleanOrNull ?: false)
                }.toMap(),
                setCoverImage = flag("setCoverImage") ?: true,
                setOrganized = flag("setOrganized") ?: false,
                skipMultipleMatches = flag("skipMultipleMatches") ?: true,
                skipSingleNamePerformers = flag("skipSingleNamePerformers") ?: true,
                performerGenders = o["performerGenders"].arr?.mapNotNull { it.stringOrNull },
                includeMalePerformers = flag("includeMalePerformers") ?: true,
            )
        }.getOrNull()
    }
}

/** Stash's built-in scraper (`pkg/scraper/autotag.go`: id `builtin_autotag`, name "Auto Tag",
 *  scrapes scenes by fragment). Every server registers it, so Identify runs without a
 *  stash-box. iOS `StashIdentifyAutoTag`. */
object StashIdentifyAutoTag {
    const val SCRAPER_ID = "builtin_autotag"
    const val NAME = "Auto Tag"
    /** The options Stash's Identify dialog gives Auto Tag when nothing is saved
     *  ("don't set organised by default", `IdentifyDialog.tsx`). */
    val defaultSourceOptions: JsonObject
        get() = JsonObject(mapOf(
            "setOrganized" to JsonPrimitive(false),
            "skipMultipleMatches" to JsonPrimitive(true),
            "skipSingleNamePerformers" to JsonPrimitive(true),
        ))
}

/** iOS `IdentifyServerSetup`: every source the server can run (Auto Tag among them), its
 *  saved setup (or Stash's own defaults) and what goes through unedited. */
class IdentifyServerSetup(
    val sources: List<Source>,
    val defaults: IdentifySelection,
    val usesServerSetup: Boolean,
    /** Tags for skipped scenes, from the server's setup; passed through. */
    val skipMultipleMatchTag: String?,
    val skipSingleNamePerformerTag: String?,
) {
    class Source(
        val id: String,
        val name: String,
        val stashBoxEndpoint: String?,
        val scraperId: String?,
        /** Options the server's setup gives this source. Sent unchanged, never edited. */
        val ownOptions: JsonObject?,
    ) {
        val isStashBox: Boolean get() = stashBoxEndpoint != null
        val sourceInput: Map<String, Any?>
            get() = if (stashBoxEndpoint != null) mapOf("stash_box_endpoint" to stashBoxEndpoint) else mapOf("scraper_id" to scraperId.orEmpty())
    }

    fun source(id: String): Source? = sources.firstOrNull { it.id == id }

    /** A remembered selection lined up with today's sources: known ones keep place and switch,
     *  new ones come last and off, vanished ones go. */
    fun aligned(selection: IdentifySelection): IdentifySelection {
        val known = sources.map { it.id }.toSet()
        val kept = selection.sources.filter { it.id in known }
        val listed = kept.map { it.id }.toSet()
        return selection.copy(sources = kept + sources.filter { it.id !in listed }.map { IdentifySelection.Source(it.id, false) })
    }

    /** `IdentifyMetadataInput` for the whole library: exactly the selection. */
    fun input(selection: IdentifySelection): Map<String, Any?> {
        val sourcesInput = selection.sources.filter { it.on }.mapNotNull { choice ->
            val source = source(choice.id) ?: return@mapNotNull null
            buildMap<String, Any?> {
                put("source", source.sourceInput)
                source.ownOptions?.let { put("options", it) }
            }
        }
        val options = buildMap<String, Any?> {
            put("fieldOptions", IdentifyField.all.map { field ->
                val value = selection.field(field.key)
                buildMap<String, Any?> {
                    put("field", field.key); put("strategy", value.strategy.raw)
                    if (field.canCreateMissing) put("createMissing", value.strategy != IdentifyStrategy.Ignore && value.createMissing)
                }
            })
            put("setCoverImage", selection.setCoverImage)
            put("setOrganized", selection.setOrganized)
            put("skipMultipleMatches", selection.skipMultipleMatches)
            put("skipSingleNamePerformers", selection.skipSingleNamePerformers)
            if (ServerCapabilities.supports031) {
                selection.performerGenders?.takeIf { it.isNotEmpty() }?.let { put("performerGenders", it) }
            } else put("includeMalePerformers", selection.includeMalePerformers)
            if (selection.skipMultipleMatches) skipMultipleMatchTag?.let { put("skipMultipleMatchTag", it) }
            if (selection.skipSingleNamePerformers) skipSingleNamePerformerTag?.let { put("skipSingleNamePerformerTag", it) }
        }
        return mapOf("sources" to sourcesInput, "options" to options, "paths" to emptyList<String>())
    }

    fun names(selection: IdentifySelection): List<String> = selection.sources.filter { it.on }.mapNotNull { source(it.id)?.name }

    companion object {
        fun boxId(endpoint: String) = "box:$endpoint"
        fun scraperId(id: String) = "scraper:$id"

        /** Stash's own Identify dialog when the server has nothing saved (`getDefaultOptions` and
         *  "default to first stash-box instance only, add auto-tag as well" in
         *  `IdentifyDialog.tsx`; iOS `fallback(sources:)`): the first stash-box and Auto Tag,
         *  every performer gender (before 0.31: male performers included). */
        fun fallback(sources: List<Source>): IdentifySelection {
            val firstBox = sources.firstOrNull { it.isStashBox }?.id
            return IdentifySelection(
                sources = sources.map { IdentifySelection.Source(it.id, it.id == firstBox || it.scraperId == StashIdentifyAutoTag.SCRAPER_ID) },
                fields = mapOf(
                    "title" to IdentifySelection.Field(IdentifyStrategy.Overwrite, false),
                    "studio" to IdentifySelection.Field(IdentifyStrategy.Merge, true),
                    "performers" to IdentifySelection.Field(IdentifyStrategy.Merge, true),
                    "tags" to IdentifySelection.Field(IdentifyStrategy.Merge, true),
                ),
                setCoverImage = true, setOrganized = false, skipMultipleMatches = true, skipSingleNamePerformers = true,
                performerGenders = null,
                includeMalePerformers = true,
            )
        }

        /** `configuration` JSON plus the scene scrapers (null when they could not be listed).
         *  Null when there is no source at all. */
        fun make(configuration: JsonObject, scrapers: List<JsonObject>?): IdentifyServerSetup? {
            val boxes = configuration["general"].obj?.get("stashBoxes").arr.orEmpty().mapNotNull { it.obj }
            val identify = configuration["defaults"].obj?.get("identify").obj
            val savedSources = identify?.get("sources").arr.orEmpty().mapNotNull { it.obj }

            // Everything the server can identify with, in the web UI's order.
            val available = mutableListOf<Source>()
            boxes.forEach { box ->
                val endpoint = box["endpoint"].stringOrNull ?: return@forEach
                available += Source(boxId(endpoint), box["name"].stringOrNull?.ifEmpty { null } ?: endpoint, endpoint, null, null)
            }
            scrapers.orEmpty().forEach { s ->
                val id = s["id"].stringOrNull ?: return@forEach
                val supported = s["scene"].obj?.get("supported_scrapes").arr.orEmpty().mapNotNull { it.stringOrNull }
                if ("FRAGMENT" in supported) available += Source(scraperId(id), s["name"].stringOrNull ?: id, null, id, null)
            }

            // The saved sources first, in their order and with their own options.
            val ordered = mutableListOf<Source>()
            savedSources.forEach { saved ->
                val ref = saved["source"].obj
                val own = saved["options"].obj?.let { withoutNulls(it) }
                val endpoint = ref?.get("stash_box_endpoint").stringOrNull
                val scraper = ref?.get("scraper_id").stringOrNull
                if (endpoint != null) {
                    available.firstOrNull { it.stashBoxEndpoint == endpoint }?.let { ordered += Source(it.id, it.name, endpoint, null, own) }
                } else if (scraper != null) {
                    // Kept even when the scraper list could not be read: the server set it up.
                    val name = available.firstOrNull { it.scraperId == scraper }?.name ?: scraper
                    ordered += Source(scraperId(scraper), name, null, scraper, own)
                }
            }
            val orderedIds = ordered.map { it.id }.toSet()
            var all = ordered + available.filter { it.id !in orderedIds }
            if (all.isEmpty()) return null
            // Without saved sources Auto Tag starts with the options Stash's dialog gives it.
            if (ordered.isEmpty()) all = all.map {
                if (it.scraperId == StashIdentifyAutoTag.SCRAPER_ID) Source(it.id, it.name, null, it.scraperId, StashIdentifyAutoTag.defaultSourceOptions) else it
            }

            val savedOptions = identify?.get("options").obj
            val usesServerSetup = ordered.isNotEmpty() || savedOptions != null
            val defaults = if (usesServerSetup) {
                val base = savedOptions?.let { selection(it) } ?: fallback(all)
                // Options saved without sources (or only ones the server no longer has): Stash's
                // dialog would start empty; stashy starts with Stash's default sources.
                base.copy(sources = if (ordered.isEmpty()) fallback(all).sources else all.map { IdentifySelection.Source(it.id, it.id in orderedIds) })
            } else fallback(all)
            return IdentifyServerSetup(
                all, defaults, usesServerSetup,
                savedOptions?.get("skipMultipleMatchTag").stringOrNull?.ifEmpty { null },
                savedOptions?.get("skipSingleNamePerformerTag").stringOrNull?.ifEmpty { null },
            )
        }

        /** Saved options as a selection, with Stash's own defaults for what is not set. */
        private fun selection(o: JsonObject): IdentifySelection {
            fun flag(k: String) = (o[k] as? JsonPrimitive)?.booleanOrNull
            val fields = o["fieldOptions"].arr.orEmpty().mapNotNull { it.obj }.mapNotNull { f ->
                val key = f["field"].stringOrNull ?: return@mapNotNull null
                val strategy = IdentifyStrategy.of(f["strategy"].stringOrNull) ?: return@mapNotNull null
                key to IdentifySelection.Field(strategy, (f["createMissing"] as? JsonPrimitive)?.booleanOrNull ?: false)
            }.toMap()
            val includeMale = flag("includeMalePerformers")
            var genders = o["performerGenders"].arr?.mapNotNull { it.stringOrNull }?.ifEmpty { null }
            // Stash reads the legacy switch as "every gender but male".
            if (genders == null && includeMale == false) genders = IdentifySelection.allGenders.filter { it != "MALE" }
            return IdentifySelection(
                sources = emptyList(), fields = fields,
                setCoverImage = flag("setCoverImage") ?: true,
                setOrganized = flag("setOrganized") ?: false,
                skipMultipleMatches = flag("skipMultipleMatches") ?: true,
                skipSingleNamePerformers = flag("skipSingleNamePerformers") ?: true,
                performerGenders = genders,
                includeMalePerformers = includeMale ?: true,
            )
        }

        /** A source's own options as the server keeps them, minus unset (null) values. */
        private fun withoutNulls(o: JsonObject): JsonObject = JsonObject(o.filterValues { it !is JsonNull }.mapValues { (_, v) ->
            when (v) {
                is JsonObject -> withoutNulls(v)
                is JsonArray -> JsonArray(v.map { (it as? JsonObject)?.let(::withoutNulls) ?: it })
                else -> v
            }
        })
    }
}

/** iOS `IdentifySelectionStore`. */
object IdentifySelectionStore {
    /** `server_task_options_identify_<serverID>`, device-local like the other task options. */
    private fun key(): String? = ServerConfigManager.activeConfig?.id?.let { "${ServerTaskOptionsStore.KEY_PREFIX}identify_$it" }

    fun saved(): IdentifySelection? = key()?.let { Prefs.string(it) }?.let { IdentifySelection.fromJson(it) }
    fun save(selection: IdentifySelection) { key()?.let { Prefs.setString(it, selection.toJson()) } }
    fun clear() { key()?.let { Prefs.remove(it) } }

    /** `configuration` reads `performerGenders`, which Stash only knows from 0.31. */
    val configurationQuery: String get() = if (ServerCapabilities.supports031) "configuration" else "configurationLegacy"

    /** Throws when the server could not be asked; null without a stash-box. */
    suspend fun fetchSetup(): IdentifyServerSetup? {
        val config = GraphQL.named(configurationQuery)["configuration"].obj ?: throw IllegalStateException("no configuration")
        // Scrapers are optional: without the list the stash-boxes still work.
        val scrapers = runCatching { GraphQL.named("listSceneScrapers")["listScrapers"].arr?.mapNotNull { it.obj } }.getOrNull()
        return IdentifyServerSetup.make(config, scrapers)
    }
}

// endregion
