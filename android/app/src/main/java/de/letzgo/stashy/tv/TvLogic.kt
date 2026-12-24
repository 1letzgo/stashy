package de.letzgo.stashy.tv

import de.letzgo.stashy.R
import de.letzgo.stashy.data.HomeRowType
import de.letzgo.stashy.data.HomeRowConfig
import de.letzgo.stashy.tr
import de.letzgo.stashy.data.FilterMode
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * Pure logic of the Android TV surface (no Compose, no Android), kept here so it can be unit
 * tested. Each piece names its tvOS counterpart.
 */

/**
 * iOS: `TVGridSpec` — fixed card width, column count from the width the container reports
 * (the sidebar takes some of it), never more than [maxColumns].
 */
data class TvGridSpec(
    val columnWidth: Float,
    val spacing: Float,
    val maxColumns: Int,
    val minColumns: Int = 1,
    val horizontalPadding: Float = 0f,
) {
    fun columnCount(availableWidth: Float): Int {
        // +spacing: n columns only have n-1 gaps.
        val usable = availableWidth - 2 * horizontalPadding + spacing
        val fitting = floor(usable / (columnWidth + spacing)).toInt()
        return fitting.coerceAtMost(maxColumns).coerceAtLeast(minColumns)
    }

    companion object {
        /** tvOS points → Android TV dp (1920 pt ≙ 960 dp). */
        const val PT = 0.5f
        /** Scene cards — catalog and detail pages (410 pt, max 4, min 2). */
        val scenes = TvGridSpec(410 * PT, 40 * PT, 4, 2)
        /** Image cards in the Images catalog and the gallery detail (300 pt, max 5, min 3). */
        val images = TvGridSpec(300 * PT, 30 * PT, 5, 3)
    }
}

/**
 * iOS: `stepSeconds()` of `TVAetherPlayerContent` — repeated Left/Right presses within 0.5 s
 * accelerate 10 → 30 → 60 s; from the third quick press on, the player switches to a
 * preview-first scrub that only commits on Select or after 1 s idle.
 */
class TvSeekAccelerator(private val window: Long = 500) {
    var streak = 0; private set
    private var lastMove = Long.MIN_VALUE / 2

    /** Seconds for a press at [nowMs]. [base] is the first rung (10 s on tvOS). */
    fun step(nowMs: Long, base: Double = 10.0): Double {
        streak = if (nowMs - lastMove < window) streak + 1 else 1
        lastMove = nowMs
        return when {
            streak >= 6 -> 60.0
            streak >= 3 -> 30.0
            else -> base
        }
    }

    /** True once the streak asks for scrub mode (third quick press). */
    val wantsScrub: Boolean get() = streak >= 3

    fun reset() { streak = 0 }
}

/**
 * iOS: `TVRemoteHoldRecognizer` — tap vs. hold of the Up/Down clicks. Android reports a held
 * key as repeated KEY_DOWNs; the hold fires once the key has been down for [thresholdMs]
 * (0.7 s like tvOS), a release before that is a tap. Taps act on release, so a hold can complete.
 */
class TvHoldTracker(private val thresholdMs: Long = 700) {
    enum class Result { None, Hold, Tap }

    private var downAt: Long? = null
    private var fired = false

    val isPressing: Boolean get() = downAt != null

    fun keyDown(nowMs: Long, repeatCount: Int): Result {
        if (repeatCount == 0 || downAt == null) {
            downAt = nowMs
            fired = false
            return Result.None
        }
        val start = downAt ?: return Result.None
        if (!fired && nowMs - start >= thresholdMs) {
            fired = true
            return Result.Hold
        }
        return Result.None
    }

    fun keyUp(nowMs: Long): Result {
        val start = downAt ?: return Result.None
        downAt = null
        if (fired) { fired = false; return Result.None }
        // A release past the threshold without a repeat in between still counts as a hold.
        return if (nowMs - start >= thresholdMs) Result.Hold else Result.Tap
    }

    fun cancel() { downAt = null; fired = false }
}

object TvFormat {
    /** iOS: `formatDuration` / `timeLabel` — `m:ss` or `h:mm:ss`, `--:--` when unknown. */
    fun time(seconds: Double?): String {
        if (seconds == null || !seconds.isFinite() || seconds < 0) return "--:--"
        val total = seconds.toInt()
        val h = total / 3600
        val m = (total % 3600) / 60
        val s = total % 60
        return if (h > 0) "%d:%02d:%02d".format(h, m, s) else "%d:%02d".format(m, s)
    }

    /** iOS: `resolutionString(for:)` of `TVSceneDetailView`. */
    fun resolution(height: Int?): String? = when {
        height == null -> null
        height >= 2160 -> "4K"
        height >= 1080 -> "HD"
        height >= 720 -> "720p"
        else -> "SD"
    }

    /** `rating100` → stars 0…5 (rounded). */
    fun stars(rating100: Int?): Int = if (rating100 == null || rating100 <= 0) 0 else (rating100 / 20.0).roundToInt()

    /** iOS: `ratingLabel(for:)` — "Rate" or "3/5". */
    fun ratingLabel(rating100: Int?): String = stars(rating100).let { if (it == 0) tr(R.string.action_rate) else "$it/5" }

    /** Card badge rating like tvOS: `rating100 / 20` with one decimal. */
    fun ratingValue(rating100: Int): String = String.format(java.util.Locale.US, "%.1f", rating100 / 20.0)

    /** iOS `tvPlaybackSpeedRow` label (`%g×`): "0.5×", "1×", "1.25×". */
    fun speed(rate: Float): String = "${rate.toString().trimEnd('0').trimEnd('.')}×"

    /** A rating change with its sign: `+3`, `-2`, `0`. */
    fun signed(value: Int): String = if (value > 0) "+$value" else "$value"

    /** Resume progress 0…1, null when nothing to show. */
    fun progress(resume: Double?, duration: Double?): Float? {
        if (resume == null || duration == null || resume <= 0 || duration <= 0 || !resume.isFinite() || !duration.isFinite()) return null
        return (resume / duration).coerceIn(0.0, 1.0).toFloat()
    }
}

/**
 * iOS: `TVMarkerRailView.activeMarkerID` — the marker whose range (`seconds` up to the next
 * marker's start) holds the playhead; the last marker owns everything after it.
 * [starts] must be sorted ascending. Returns an index into [starts] or null.
 */
fun activeMarkerIndex(starts: List<Double>, currentTime: Double): Int? {
    for (i in starts.indices) {
        val upper = if (i + 1 < starts.size) starts[i + 1] else Double.MAX_VALUE
        if (currentTime >= starts[i] && currentTime < upper) return i
    }
    return null
}

/**
 * iOS: `TVMarkerNavigation` — where a marker list starts and where Previous / Next marker go,
 * shared by the player's marker row, its rail and the scene page's marker row. [starts] sorted.
 */
object TvMarkerNav {
    /** The last marker starting at or before [time]; the first one while [time] lies before all. */
    fun entryIndex(starts: List<Double>, time: Double): Int? {
        if (starts.isEmpty()) return null
        return starts.indexOfLast { it <= time }.takeIf { it >= 0 } ?: 0
    }

    /** The marker last jumped to (Previous / Next or a rail pick); the player clears it on any manual seek. */
    data class Jump(val index: Int, val atMs: Long)

    /** Previous / Next as marker indexes; the row's labels and actions both read this one result. */
    data class Targets(val previous: Int?, val next: Int?)

    /** While the seek is in flight the player still reports the old position. */
    const val SEEK_IN_FLIGHT_MS = 3000L
    /** How far past the jumped-to marker's start the playhead still counts as "just landed": a
     *  keyframe landing several seconds late plus a few seconds of watching. */
    const val LANDED_WINDOW = 15.0
    /** A keyframe may also land this far before the start. */
    const val EARLY_LANDING = 5.0
    /** Without a fresh jump: within this many seconds of a marker's start Previous goes to the one
     *  before it, later it restarts the current marker. */
    const val PREVIOUS_SLACK = 3.0

    /**
     * iOS: `TVMarkerNavigation.isJumpActive`. The jump still counts while its seek is in flight
     * or the playhead is still near the jumped-to marker — the seek lands on a keyframe, often
     * seconds after the start. The window ends early at the next marker.
     */
    fun isJumpActive(starts: List<Double>, playhead: Double, jump: Jump?, nowMs: Long): Boolean {
        if (jump == null || jump.index !in starts.indices) return false
        val start = starts[jump.index]
        val nextStart = starts.getOrNull(jump.index + 1) ?: Double.MAX_VALUE
        val windowEnd = minOf(start + LANDED_WINDOW, nextStart)
        val inFlight = nowMs - jump.atMs < SEEK_IN_FLIGHT_MS
        val nearJumped = playhead >= start - EARLY_LANDING && playhead < windowEnd
        return inFlight || nearJumped
    }

    /**
     * iOS: `TVMarkerNavigation.currentIndex`. The current marker: the one just jumped to while
     * that jump counts, otherwise the last one starting at or before the playhead; null before
     * every marker. The rail outlines it and scrolls to it, Previous / Next count from it.
     */
    fun currentIndex(starts: List<Double>, playhead: Double, jump: Jump?, nowMs: Long): Int? {
        if (jump != null && isJumpActive(starts, playhead, jump, nowMs)) return jump.index
        return starts.indexOfLast { it <= playhead }.takeIf { it >= 0 }
    }

    /** iOS: `TVMarkerNavigation.targets`. While the jump counts, Previous / Next go from its index. */
    fun targets(starts: List<Double>, playhead: Double, jump: Jump?, nowMs: Long): Targets {
        if (jump != null && isJumpActive(starts, playhead, jump, nowMs)) {
            return Targets(
                previous = (jump.index - 1).takeIf { it >= 0 },
                next = (jump.index + 1).takeIf { it < starts.size },
            )
        }
        return Targets(
            previous = starts.indexOfLast { it < playhead - PREVIOUS_SLACK }.takeIf { it >= 0 },
            next = starts.indexOfFirst { it > playhead + 0.5 }.takeIf { it >= 0 },
        )
    }
}

/** iOS: the per-catalog sort pickers of `TVScenesView`, `TVPerformersView` … (order and labels). */
object TvSortLabels {
    val scenes get() = listOf(
        "random" to tr(R.string.random), "dateDesc" to tr(R.string.recently_released), "dateAsc" to tr(R.string.oldest_first),
        "createdAtDesc" to tr(R.string.recently_added), "createdAtAsc" to tr(R.string.oldest_added),
        "lastPlayedAtDesc" to tr(R.string.recently_played), "lastPlayedAtAsc" to tr(R.string.least_recently_played),
        "titleAsc" to tr(R.string.title_z), "titleDesc" to tr(R.string.title_z_2),
        "durationDesc" to tr(R.string.longest_first), "durationAsc" to tr(R.string.shortest_first),
        "playCountDesc" to tr(R.string.most_viewed), "playCountAsc" to tr(R.string.least_viewed),
        "oCounterDesc" to tr(R.string.o_count_high_low), "oCounterAsc" to tr(R.string.o_count_low_high),
        "ratingDesc" to tr(R.string.highest_rated), "ratingAsc" to tr(R.string.lowest_rated),
    )
    val performers get() = listOf(
        "random" to tr(R.string.random), "nameAsc" to tr(R.string.name_z), "nameDesc" to tr(R.string.name_z_2),
        "sceneCountDesc" to tr(R.string.most_scenes), "sceneCountAsc" to tr(R.string.least_scenes),
        "birthdateDesc" to tr(R.string.youngest_first), "birthdateAsc" to tr(R.string.oldest_first),
        "oCountDesc" to tr(R.string.o_count_high_low), "oCountAsc" to tr(R.string.o_count_low_high),
        "ratingDesc" to tr(R.string.highest_rated), "ratingAsc" to tr(R.string.lowest_rated),
        "createdAtDesc" to tr(R.string.recently_added), "createdAtAsc" to tr(R.string.oldest_added),
        "updatedAtDesc" to tr(R.string.recently_updated), "updatedAtAsc" to tr(R.string.least_recently_updated),
    )
    val studios get() = listOf(
        "random" to tr(R.string.random), "nameAsc" to tr(R.string.name_z), "nameDesc" to tr(R.string.name_z_2),
        "sceneCountDesc" to tr(R.string.most_scenes), "sceneCountAsc" to tr(R.string.least_scenes),
        "createdAtDesc" to tr(R.string.recently_added), "createdAtAsc" to tr(R.string.oldest_added),
        "updatedAtDesc" to tr(R.string.recently_updated), "updatedAtAsc" to tr(R.string.least_recently_updated),
    )
    val tags get() = listOf(
        "random" to tr(R.string.random), "nameAsc" to tr(R.string.name_z), "nameDesc" to tr(R.string.name_z_2),
        "sceneCountDesc" to tr(R.string.most_scenes), "sceneCountAsc" to tr(R.string.least_scenes),
        "createdAtDesc" to tr(R.string.recently_added), "createdAtAsc" to tr(R.string.oldest_added),
        "updatedAtDesc" to tr(R.string.recently_updated), "updatedAtAsc" to tr(R.string.least_recently_updated),
    )
    val groups get() = listOf(
        "random" to tr(R.string.random), "nameAsc" to tr(R.string.name_z), "nameDesc" to tr(R.string.name_z_2),
        "sceneCountDesc" to tr(R.string.most_scenes), "sceneCountAsc" to tr(R.string.least_scenes),
        "dateDesc" to tr(R.string.newest_first), "dateAsc" to tr(R.string.oldest_first),
        "ratingDesc" to tr(R.string.highest_rated), "ratingAsc" to tr(R.string.lowest_rated),
        "createdAtDesc" to tr(R.string.recently_added), "createdAtAsc" to tr(R.string.oldest_added),
        "updatedAtDesc" to tr(R.string.recently_updated), "updatedAtAsc" to tr(R.string.least_recently_updated),
    )
    val galleries get() = listOf(
        "random" to tr(R.string.random), "titleAsc" to tr(R.string.title_z), "titleDesc" to tr(R.string.title_z_2),
        "dateDesc" to tr(R.string.newest_first), "dateAsc" to tr(R.string.oldest_first),
        "imageCountDesc" to tr(R.string.most_images), "imageCountAsc" to tr(R.string.least_images),
        "ratingDesc" to tr(R.string.highest_rated), "ratingAsc" to tr(R.string.lowest_rated),
        "createdAtDesc" to tr(R.string.recently_added), "createdAtAsc" to tr(R.string.oldest_added),
        "updatedAtDesc" to tr(R.string.recently_updated), "updatedAtAsc" to tr(R.string.least_recently_updated),
    )
    val images get() = listOf(
        "random" to tr(R.string.random), "titleAsc" to tr(R.string.title_z), "titleDesc" to tr(R.string.title_z_2),
        "dateDesc" to tr(R.string.newest_first), "dateAsc" to tr(R.string.oldest_first),
        "ratingDesc" to tr(R.string.highest_rated), "ratingAsc" to tr(R.string.lowest_rated),
        "createdAtDesc" to tr(R.string.recently_added), "createdAtAsc" to tr(R.string.oldest_added),
        "updatedAtDesc" to tr(R.string.recently_updated), "updatedAtAsc" to tr(R.string.least_recently_updated),
    )

    val markers get() = de.letzgo.stashy.data.SceneMarkerSortOption.entries.map { it.raw to it.displayName }

    fun options(mode: FilterMode): List<Pair<String, String>> = when (mode) {
        FilterMode.Scenes -> scenes
        FilterMode.Performers -> performers
        FilterMode.Studios -> studios
        FilterMode.Tags -> tags
        FilterMode.Groups -> groups
        FilterMode.Galleries -> galleries
        FilterMode.Images -> images
        FilterMode.SceneMarkers -> markers
        else -> emptyList()
    }

    /** tvOS fallback sort of each catalog when nothing is configured. */
    fun defaultRaw(mode: FilterMode): String = when (mode) {
        FilterMode.Scenes, FilterMode.Galleries, FilterMode.Images -> "dateDesc"
        FilterMode.SceneMarkers -> "createdAtDesc"
        else -> "nameAsc"
    }

    fun label(mode: FilterMode, raw: String): String = options(mode).firstOrNull { it.first == raw }?.second ?: raw
}

/**
 * iOS: `TVNavigationStore` + the selection binding of `TVMainTabView` — one back stack per
 * sidebar entry, kept outside the view tree. Generic so the rules can be tested without Compose.
 */
class TvStacks<R>(private val roots: Set<TvRootTab>) {
    private val stacks = HashMap<TvRootTab, List<R>>()

    fun stack(tab: TvRootTab): List<R> = stacks[tab].orEmpty()
    fun top(tab: TvRootTab): R? = stacks[tab]?.lastOrNull()
    fun hasPushedPages(tab: TvRootTab) = stack(tab).isNotEmpty()

    fun push(tab: TvRootTab, route: R) { stacks[tab] = stack(tab) + route }

    /** Returns the popped route, null at the root. */
    fun pop(tab: TvRootTab): R? {
        val s = stack(tab)
        if (s.isEmpty()) return null
        stacks[tab] = s.dropLast(1)
        return s.last()
    }

    fun popToRoot(tab: TvRootTab) { stacks[tab] = emptyList() }

    /** Server switch: pushed pages belong to the old server (their ids). */
    fun reset() = stacks.clear()

    /**
     * Sidebar selection. Re-selecting the active entry pops to its root; leaving Settings
     * pops its pushed pages (they are not sticky on tvOS). Returns the new selected tab.
     */
    fun select(current: TvRootTab, target: TvRootTab): TvRootTab {
        if (target == current) {
            popToRoot(target)
            return target
        }
        if (current == TvRootTab.Settings) popToRoot(TvRootTab.Settings)
        return target
    }

    /** iOS: hiding the active library section falls back to Home. */
    fun validated(current: TvRootTab, visible: Set<TvRootTab>): TvRootTab =
        if (current in visible || current in roots) current else TvRootTab.Home
}

/** iOS: `TVRootTab` — the sidebar entries. */
enum class TvRootTab(@androidx.annotation.StringRes private val titleRes: Int) {
    Search(R.string.search), Home(R.string.home),
    /** iOS `TVRootTab.feeds` — directly under Home, hideable like the iOS Feeds tab (`AppTab.Reels`). */
    Feeds(R.string.feeds),
    Scenes(R.string.scenes), Performers(R.string.performers), Studios(R.string.studios), Tags(R.string.tags),
    Groups(R.string.groups), Galleries(R.string.galleries), Images(R.string.images), Markers(R.string.markers),
    /** iOS `TVRootTab.discover` — the stashy+ tools Match and RateMe; stays visible while locked. */
    Discover(R.string.discover),
    Settings(R.string.settings);
    /** Read on use: a constant must not freeze its text at class load. */
    val title: String get() = tr(titleRes)

    val isLibrary: Boolean get() = this !in setOf(Search, Home, Feeds, Discover, Settings)

    companion object {
        /** Always visible (the iOS `live` set: home, search, discover, settings). */
        val fixed = setOf(Search, Home, Discover, Settings)
        val library = listOf(Scenes, Performers, Studios, Tags, Groups, Galleries, Images, Markers)
    }
}

/** iOS: `StashImage.isGifFile` — any of the file names / paths / title ending in `.gif`. */
val de.letzgo.stashy.data.StashImage.isGifFile: Boolean get() {
    val candidates = listOf(visualFiles?.firstOrNull()?.basename, visualFiles?.firstOrNull()?.path, paths?.image, paths?.preview, paths?.thumbnail, title)
    return candidates.any { c -> c?.substringBefore('?')?.lowercase()?.endsWith(".gif") == true }
}

/** iOS: `StashImage.performerPillText` — first performer, "+n" for the rest. */
val de.letzgo.stashy.data.StashImage.performerPillText: String? get() {
    val list = performers.orEmpty()
    val first = list.firstOrNull()?.name ?: return null
    return if (list.size > 1) "$first +${list.size - 1}" else first
}

/** iOS: `StashImage.displayTitle` — title, else the file name. */
val de.letzgo.stashy.data.StashImage.tvDisplayTitle: String? get() =
    title?.takeIf { it.isNotBlank() } ?: visualFiles?.firstOrNull()?.basename?.takeIf { it.isNotBlank() }

/** Still images only (tvOS hides GIFs and videos in every image grid and the viewer). */
fun List<de.letzgo.stashy.data.StashImage>.tvStillImages() = filter { !it.isGifFile && !it.isVideo }

/** iOS: `TVSecurityManager.sha256Hex` — PIN hash `sha256(pin + ":" + salt)`, lowercase hex. */
object TvPinHash {
    fun hash(pin: String, salt: String): String {
        val digest = java.security.MessageDigest.getInstance("SHA-256").digest("$pin:$salt".toByteArray(Charsets.UTF_8))
        return digest.joinToString("") { "%02x".format(it) }
    }
}

/** iOS `TVSimilarScenesModel` (Up Next): which scene follows a finished one. */
object TvUpNext {
    /** The best match not played in this session that has a video. */
    fun <T> pick(candidates: List<T>, played: Set<String>, id: (T) -> String, playable: (T) -> Boolean): T? =
        candidates.firstOrNull { id(it) !in played && playable(it) }

    fun pick(candidates: List<de.letzgo.stashy.data.Scene>, played: Set<String>, playable: (de.letzgo.stashy.data.Scene) -> Boolean) =
        pick(candidates, played, { it.id }, playable)
}

/**
 * iOS: `HomeRowType.tvTitle` / `isAvailableOnTV` and the reordering of `TVHomeRowsSettingsView`.
 * The rows live in the store shared with the phone's dashboard settings (`TabManager.homeRows`).
 */
object TvHomeRows {
    /** Row heading on the TV Home: streaming-app wording instead of the phone's "Scenes - New". */
    @androidx.annotation.StringRes
    fun titleRes(type: HomeRowType): Int = when (type) {
        HomeRowType.LastPlayed -> R.string.continue_watching
        HomeRowType.Channels -> R.string.channels
        HomeRowType.Newest3Min -> R.string.new_releases
        HomeRowType.LastAdded3Min -> R.string.recently_added
        HomeRowType.MostViewed3Min -> R.string.most_viewed
        HomeRowType.TopCounter3Min -> R.string.top_o_count
        HomeRowType.TopRating3Min -> R.string.top_rated
        HomeRowType.Random -> R.string.random_picks
        HomeRowType.NewPerformers -> R.string.new_performers
        HomeRowType.PerformersHighestSceneCount -> R.string.top_performers
        HomeRowType.PerformersHighestOCount -> R.string.performers_by_o_count
        HomeRowType.PerformersHighestRating -> R.string.top_rated_performers
        HomeRowType.NewStudios -> R.string.new_studios
        HomeRowType.StudiosHighestSceneCount -> R.string.top_studios
        HomeRowType.NewGalleries -> R.string.new_galleries
        HomeRowType.RecentlyUpdatedGalleries -> R.string.recently_updated_galleries
        HomeRowType.GalleriesHighestImageCount -> R.string.largest_galleries
        HomeRowType.Statistics, HomeRowType.Recommendations, HomeRowType.ForgottenFavorites, HomeRowType.CustomFilter -> type.titleRes
    }

    /** These stay in the shared store but are neither shown nor offered on the TV. */
    fun isAvailable(type: HomeRowType): Boolean =
        type != HomeRowType.Statistics && type != HomeRowType.Recommendations && type != HomeRowType.ForgottenFavorites &&
            type != HomeRowType.CustomFilter

    /** Sort the scenes list opens with from "See All" (scene rows only). */
    fun seeAllSort(type: HomeRowType): String? = when (type) {
        HomeRowType.LastPlayed -> "lastPlayedAtDesc"
        HomeRowType.LastAdded3Min -> "createdAtDesc"
        HomeRowType.MostViewed3Min -> "playCountDesc"
        HomeRowType.TopCounter3Min -> "oCounterDesc"
        HomeRowType.TopRating3Min -> "ratingDesc"
        HomeRowType.Random -> "random"
        HomeRowType.Newest3Min -> "dateDesc"
        else -> null
    }

    private val startingRows = listOf(
        HomeRowType.LastPlayed, HomeRowType.Channels, HomeRowType.Newest3Min, HomeRowType.LastAdded3Min,
        HomeRowType.PerformersHighestSceneCount, HomeRowType.TopRating3Min, HomeRowType.StudiosHighestSceneCount, HomeRowType.Random,
    )
    private val startingOff = listOf(
        HomeRowType.MostViewed3Min, HomeRowType.TopCounter3Min, HomeRowType.NewPerformers, HomeRowType.PerformersHighestRating,
        HomeRowType.PerformersHighestOCount, HomeRowType.NewStudios, HomeRowType.NewGalleries, HomeRowType.RecentlyUpdatedGalleries,
        HomeRowType.GalleriesHighestImageCount, HomeRowType.Statistics, HomeRowType.Recommendations, HomeRowType.ForgottenFavorites,
    )

    /** iOS `applyTVHomeRowDefaultsIfNeeded`: the TV's own starting set; known rows keep their id. */
    fun defaults(existing: List<HomeRowConfig>): List<HomeRowConfig> =
        (startingRows.map { it to true } + startingOff.map { it to false }).mapIndexed { i, (type, enabled) ->
            existing.firstOrNull { it.type == type }?.copy(isEnabled = enabled, sortOrder = i)
                ?: HomeRowConfig(title = type.defaultTitle, isEnabled = enabled, sortOrder = i, type = type)
        } + existing.filter { it.type == HomeRowType.CustomFilter }
            .mapIndexed { i, row -> row.copy(sortOrder = startingRows.size + startingOff.size + i) }

    /** Rows offered on the TV, in order. */
    fun visible(all: List<HomeRowConfig>): List<HomeRowConfig> = all.filter { isAvailable(it.type) }

    fun canMove(all: List<HomeRowConfig>, id: String, step: Int): Boolean {
        val rows = visible(all)
        val index = rows.indexOfFirst { it.id == id }
        return index >= 0 && index + step in rows.indices
    }

    /**
     * Moves [id] past its neighbour among the TV's rows; entries hidden on the TV are stepped
     * over and keep their place. The result is `from` → `to` for `TabManager.moveHomeRow`.
     */
    fun move(all: List<HomeRowConfig>, id: String, step: Int): Pair<Int, Int>? {
        if (!canMove(all, id, step)) return null
        val rows = visible(all)
        return target(all, id, rows[rows.indexOfFirst { it.id == id } + step].id, before = step < 0)
    }

    fun moveToTop(all: List<HomeRowConfig>, id: String): Pair<Int, Int>? =
        visible(all).firstOrNull()?.takeIf { it.id != id }?.let { target(all, id, it.id, before = true) }

    private fun target(all: List<HomeRowConfig>, id: String, neighbour: String, before: Boolean): Pair<Int, Int>? {
        val from = all.indexOfFirst { it.id == id }
        val anchor = all.filter { it.id != id }.indexOfFirst { it.id == neighbour }
        return if (from < 0 || anchor < 0) null else from to (if (before) anchor else anchor + 1)
    }
}

/** iOS: `TVImageSlideshowView` — interval, stepping and the slow zoom's anchors. */
object TvSlideshow {
    const val INTERVAL_KEY = "tv_slideshow_interval"
    val intervals = listOf(3, 5, 10)
    const val DEFAULT_INTERVAL = 5
    /** Ken Burns zoom at the end of an image. */
    const val ZOOM = 1.06f
    private val anchors = listOf(0.35f to 0.35f, 0.65f to 0.6f, 0.6f to 0.35f, 0.4f to 0.65f)

    fun interval(stored: Int): Int = stored.takeIf { it in intervals } ?: DEFAULT_INTERVAL
    fun nextInterval(current: Int): Int = intervals[(intervals.indexOf(interval(current)) + 1) % intervals.size]
    fun anchor(index: Int): Pair<Float, Float> = anchors[index.mod(anchors.size)]

    /**
     * Index after a step of [delta] (±1), or null for "stay": past the end while the list still
     * has pages to load, and before the start as long as the real end is not known.
     */
    fun step(index: Int, count: Int, delta: Int, hasMore: Boolean): Int? = when {
        count <= 1 -> null
        index + delta in 0 until count -> index + delta
        hasMore -> null
        else -> (index + delta).mod(count)
    }

    /** The next page is asked for three images before the end. */
    fun needsMore(index: Int, count: Int, hasMore: Boolean): Boolean = hasMore && index >= count - 3
}

/** Pure parts of `TVRateMeView`. */
object TvRateMe {
    /** iOS: `isStarFilled` — the rating being written, else the focused star previews its own. */
    fun isStarFilled(star: Int, draftRating100: Int?, focusedStar: Int?): Boolean =
        if (draftRating100 != null) star * 20 <= draftRating100 else focusedStar != null && star <= focusedStar
}

/** What the Match page shows; each stage has one button that takes the focus when it appears. */
enum class TvMatchStage {
    Loading, Victory, Starters, Saved, SaveFailed, Duel,

    /** Charts, the pool settings, or a duel that could not load: only the header is certain. */
    Other;

    companion object {
        fun of(
            isBattle: Boolean, hasVictor: Boolean, needsStarter: Boolean, hasStarters: Boolean,
            bracketFinished: Boolean, bracketSaved: Boolean, hasPair: Boolean, isLoading: Boolean,
        ): TvMatchStage = when {
            !isBattle -> Other
            hasVictor -> Victory
            needsStarter -> if (hasStarters) Starters else if (isLoading) Loading else Other
            bracketFinished -> if (bracketSaved) Saved else if (isLoading) Loading else SaveFailed
            hasPair -> Duel
            isLoading -> Loading
            else -> Other
        }
    }
}
