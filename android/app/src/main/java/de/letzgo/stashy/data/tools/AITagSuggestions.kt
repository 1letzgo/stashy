package de.letzgo.stashy.data.tools

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import de.letzgo.stashy.data.GraphQL
import de.letzgo.stashy.data.Prefs
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.data.SceneMarker
import de.letzgo.stashy.data.ServerConfigManager
import de.letzgo.stashy.data.StashImage
import de.letzgo.stashy.data.StashyPlus
import de.letzgo.stashy.data.Tag
import de.letzgo.stashy.data.arr
import de.letzgo.stashy.data.obj
import de.letzgo.stashy.data.stringOrNull
import de.letzgo.stashy.data.vars
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.builtins.MapSerializer
import kotlinx.serialization.builtins.serializer
import java.io.File
import kotlin.coroutines.coroutineContext

// iOS: `AITagSuggestionManager.swift` — Tag Suggestion (stashy+): tags proposed from the
// library's own statistics. The whole library is counted once into a local model (performer,
// gallery, studio and library-wide tag counts plus tag co-occurrence); suggestions are plain
// lookups in it — no network round trip while browsing, nothing leaves the device.

// MARK: - Model

/** iOS: `AITagSuggestion`. */
data class AITagSuggestion(val tag: Tag, val confidence: Double, val source: Source) {
    /** iOS: `AITagSuggestion.Source` (raw values identical). */
    enum class Source(val raw: String) {
        /** how often this performer carries the tag */
        Performer("performer"),
        /** how often this gallery carries the tag */
        Gallery("gallery"),
        /** how often this studio carries the tag */
        Studio("studio"),
        /** co-occurrence with the tags the item already has */
        Related("related"),
        /** the tag's name or an alias stands in the item's title */
        Title("title"),
        /** a marker of the scene carries the tag */
        Marker("marker"),
        /** the scenes closest to this one carry the tag */
        Similar("similar"),
    }

    val id: String get() = tag.id
}

/**
 * iOS: `AITagTarget` — what a suggestion is made for. Scenes, markers and pictures all reach
 * the same statistics; only the write path differs.
 */
data class AITagTarget(
    val kind: Kind,
    val entityId: String,
    /** Everything the item carries, primary tag included. */
    val tags: List<Tag>,
    /** A marker's primary tag is set separately in Stash and must stay out of `tag_ids`. */
    val primaryTagId: String? = null,
    val performerIds: List<String> = emptyList(),
    val studioId: String? = null,
    val galleryIds: List<String> = emptyList(),
    val title: String? = null,
    /** Scenes: the tags of the scene's markers, when the scene was loaded with them. */
    val markerTagIds: List<String> = emptyList(),
    /** Scenes: the scene's date, to recognise scenes of one shoot. */
    val date: String? = null,
) {
    enum class Kind(val raw: String) { Image("image"), Scene("scene"), Marker("marker") }

    val id: String get() = "${kind.raw}-$entityId"

    companion object {
        fun image(image: StashImage) = AITagTarget(
            kind = Kind.Image,
            entityId = image.id,
            tags = image.tags.orEmpty().map { Tag(id = it.id, name = it.name ?: "") },
            performerIds = image.performers.orEmpty().map { it.id },
            studioId = image.studio?.id,
            galleryIds = image.galleries.orEmpty().map { it.id },
            title = image.title,
        )

        fun scene(scene: Scene) = AITagTarget(
            kind = Kind.Scene,
            entityId = scene.id,
            tags = scene.tags.orEmpty(),
            performerIds = scene.performers.map { it.id },
            studioId = scene.studio?.id,
            galleryIds = scene.galleries.orEmpty().map { it.id },
            title = scene.title,
            markerTagIds = scene.sceneMarkers.orEmpty().flatMap { m -> listOfNotNull(m.primaryTag?.id) + m.tags.orEmpty().map { it.id } }.distinct(),
            date = scene.date,
        )

        /** Markers are tagged as themselves; their scene supplies the performers. */
        fun marker(marker: SceneMarker): AITagTarget {
            val tags = marker.tags.orEmpty().map { Tag(id = it.id, name = it.name ?: "") }.toMutableList()
            val primary = marker.primaryTag
            if (primary != null && tags.none { it.id == primary.id }) tags.add(0, Tag(id = primary.id, name = primary.name ?: ""))
            return AITagTarget(
                kind = Kind.Marker,
                entityId = marker.id,
                tags = tags,
                primaryTagId = primary?.id,
                performerIds = marker.scene?.performers.orEmpty().map { it.id },
            )
        }
    }
}

/**
 * The counts of one kind of item (scenes or images). Scenes and images are counted apart: an
 * image library is usually far larger and tagged with another vocabulary, and mixed in it
 * would decide what a scene is offered.
 */
@Serializable
data class AITagKindStats(
    /** Items counted here. Images beyond [AITagStatsMath.GALLERY_IMAGE_CAP] of a gallery are not. */
    val itemCount: Int = 0,
    /** performer id → tag id → number of that performer's items carrying the tag */
    val performerCounts: Map<String, Map<String, Int>> = emptyMap(),
    val performerTotals: Map<String, Int> = emptyMap(),
    val studioCounts: Map<String, Map<String, Int>> = emptyMap(),
    val studioTotals: Map<String, Int> = emptyMap(),
    /** tag id → co-occurring tag id → number of items carrying both (strongest associations only) */
    val pairCounts: Map<String, Map<String, Int>> = emptyMap(),
    val tagTotals: Map<String, Int> = emptyMap(),
    /** tag id → tags that should meet it by chance but (almost) never do: they rule each other out */
    val excludes: Map<String, List<String>> = emptyMap(),
)

/**
 * iOS: `AITagStatsModel` — everything counted from the library, persisted per server as
 * `AITagStats/<key>.json`. Same JSON keys as iOS; `builtAt` is seconds since 2001-01-01 like
 * Swift's default `JSONEncoder` date strategy.
 */
@Serializable
data class AITagStatsModel(
    val version: Int,
    val builtAt: Double,
    /** Every tagged scene and image the build read. */
    val itemCount: Int,
    val tags: List<Tag>,
    val scenes: AITagKindStats = AITagKindStats(),
    val images: AITagKindStats = AITagKindStats(),
    /** gallery id → tag id → number of that gallery's items carrying the tag (every item, no cap) */
    val galleryCounts: Map<String, Map<String, Int>> = emptyMap(),
    val galleryTotals: Map<String, Int> = emptyMap(),
    /** tag id → its aliases, for finding a tag in a title */
    val aliases: Map<String, List<String>> = emptyMap(),
) {
    val builtAtMillis: Long get() = ((builtAt + AITagStatsMath.REFERENCE_DATE_OFFSET) * 1000).toLong()
}

/**
 * iOS: `LocalSceneIndex` — every scene of the library (tagged or not) in a few ids and numbers, persisted beside the
 * statistics as `AITagStats/<key>.scenes.json`. For You scores the whole library from it on the
 * device; only its picks are loaded from the server. [builtAt] is epoch milliseconds.
 */
@Serializable
data class LocalSceneIndex(
    val builtAt: Long,
    val scenes: List<Entry>,
    val performerNames: Map<String, String>,
    val studioNames: Map<String, String>,
    val tagNames: Map<String, String> = emptyMap(),
) {
    /** Tag / performer / studio ids; play count, O count, rating, last played (epoch ms), watched seconds, duration. */
    @Serializable
    data class Entry(
        val id: String,
        val title: String? = null,
        val t: List<String> = emptyList(),
        val p: List<String> = emptyList(),
        val s: String? = null,
        val pc: Int = 0,
        val oc: Int = 0,
        val r: Int? = null,
        val lp: Long? = null,
        val pd: Double? = null,
        val d: Double? = null,
        /** The scene as the lists load it (`SceneListFields`), for its card. */
        val scene: Scene? = null,
    ) {
        /** Played from this app: counts at once, not only after the next statistics build. */
        fun playedNow(nowMillis: Long): Entry = copy(
            pc = pc + 1, lp = nowMillis,
            scene = scene?.copy(playCount = pc + 1, lastPlayedAt = java.time.Instant.ofEpochMilli(nowMillis).toString()),
        )
    }
}

/** One counted item (scene or image): ids only. */
data class AITagStatsItem(
    val tagIds: List<String>,
    val performerIds: List<String> = emptyList(),
    val galleryIds: List<String> = emptyList(),
    val studioId: String? = null,
    val isImage: Boolean = false,
)

/** iOS: `BulkScope` / `BulkPlan` of the manager. */
enum class AITagBulkScope { Gallery, Performer }

data class AITagBulkPlan(val scope: AITagBulkScope, val tag: Tag, val imageIds: List<String>, val sceneIds: List<String>) {
    val id: String get() = "$scope-${tag.id}"
    val total: Int get() = imageIds.size + sceneIds.size
}

/** iOS: `AITagSuggestionManager.ModelState`. */
sealed class AITagModelState {
    object Idle : AITagModelState()
    object Loading : AITagModelState()
    data class Building(val processed: Int, val total: Int) : AITagModelState()
    data class Ready(val items: Int) : AITagModelState()
    data class Failed(val message: String) : AITagModelState()
}

/**
 * iOS: the `NotificationCenter` posts of the manager (`SceneTagsUpdated`, `ImageTagsUpdated`,
 * `MarkerTagsUpdated`, `BulkTagsApplied`) so open lists can patch themselves.
 */
sealed class AITagUpdateEvent {
    data class TagsUpdated(val kind: AITagTarget.Kind, val entityId: String, val tags: List<Tag>) : AITagUpdateEvent()
    data class BulkTagsApplied(val tag: Tag, val imageIds: List<String>, val sceneIds: List<String>) : AITagUpdateEvent()
}

// MARK: - Pure statistics (unit-tested)

/** What [AITagStatsBuilder.absorb] did with an item. */
enum class AITagAbsorbed {
    /** No tags: not counted anywhere. */
    Skipped,
    /** An image beyond the cap of its gallery: counted for the gallery only. */
    GalleryOnly,
    Counted,
}

/** How the co-occurrence matrix is cut down: (pairs, tag totals, item count, limit). */
typealias AITagPairTrim = (Map<String, Map<String, Int>>, Map<String, Int>, Int, Int) -> Map<String, Map<String, Int>>

/** Counts items into the statistics model (iOS: `absorb` inside `performBuild`). */
class AITagStatsBuilder(private val galleryImageCap: Int = AITagStatsMath.GALLERY_IMAGE_CAP) {
    /** The counts of one kind of item while they are collected. */
    class Kind {
        var itemCount = 0
        val performerCounts = HashMap<String, HashMap<String, Int>>()
        val performerTotals = HashMap<String, Int>()
        val studioCounts = HashMap<String, HashMap<String, Int>>()
        val studioTotals = HashMap<String, Int>()
        val pairCounts = HashMap<String, HashMap<String, Int>>()
        val tagTotals = HashMap<String, Int>()

        fun absorb(item: AITagStatsItem) {
            val tagIds = item.tagIds
            itemCount += 1
            for (t in tagIds) tagTotals.bump(t)
            for (t in tagIds) for (other in tagIds) if (other != t) pairCounts.getOrPut(t) { HashMap() }.bump(other)
            for (p in item.performerIds) {
                performerTotals.bump(p)
                val scope = performerCounts.getOrPut(p) { HashMap() }
                tagIds.forEach { scope.bump(it) }
            }
            item.studioId?.let { s ->
                studioTotals.bump(s)
                val scope = studioCounts.getOrPut(s) { HashMap() }
                tagIds.forEach { scope.bump(it) }
            }
        }

        fun freeze(partnersPerTag: Int, trim: AITagPairTrim) = AITagKindStats(
            itemCount = itemCount,
            performerCounts = performerCounts.mapValues { it.value.toMap() },
            performerTotals = performerTotals.toMap(),
            studioCounts = studioCounts.mapValues { it.value.toMap() },
            studioTotals = studioTotals.toMap(),
            pairCounts = trim(pairCounts, tagTotals, itemCount, partnersPerTag),
            tagTotals = tagTotals.toMap(),
            excludes = AITagStatsMath.exclusions(pairCounts, tagTotals, itemCount),
        )
    }

    val scenes = Kind()
    val images = Kind()
    val galleryCounts = HashMap<String, HashMap<String, Int>>()
    val galleryTotals = HashMap<String, Int>()
    /** Images of each gallery that went into [images] so far. */
    private val galleryImagesCounted = HashMap<String, Int>()

    /**
     * Items without tags are not counted. A gallery is usually one shoot whose images repeat the
     * same tags, so only its first [galleryImageCap] images count as observations about a
     * performer, a studio or tags that go together: one large gallery would otherwise decide
     * them. The gallery's own counts take every image.
     */
    fun absorb(item: AITagStatsItem): AITagAbsorbed {
        val tagIds = item.tagIds
        if (tagIds.isEmpty()) return AITagAbsorbed.Skipped
        for (g in item.galleryIds) {
            galleryTotals.bump(g)
            val scope = galleryCounts.getOrPut(g) { HashMap() }
            tagIds.forEach { scope.bump(it) }
        }
        if (!item.isImage) {
            scenes.absorb(item)
            return AITagAbsorbed.Counted
        }
        val gallery = item.galleryIds.firstOrNull()
        if (gallery != null) {
            val counted = galleryImagesCounted[gallery] ?: 0
            if (counted >= galleryImageCap) return AITagAbsorbed.GalleryOnly
            galleryImagesCounted[gallery] = counted + 1
        }
        images.absorb(item)
        return AITagAbsorbed.Counted
    }

    /** Trims the co-occurrence matrices and freezes everything into a model. */
    fun build(
        tags: List<Tag>,
        itemCount: Int,
        builtAt: Double,
        partnersPerTag: Int = AITagStatsMath.PARTNERS_PER_TAG,
        trim: AITagPairTrim = AITagStatsMath::trimPairs,
        aliases: Map<String, List<String>> = emptyMap(),
    ) = AITagStatsModel(
        version = AITagStatsMath.MODEL_VERSION,
        builtAt = builtAt,
        itemCount = itemCount,
        tags = tags,
        scenes = scenes.freeze(partnersPerTag, trim),
        images = images.freeze(partnersPerTag, trim),
        galleryCounts = galleryCounts.mapValues { it.value.toMap() },
        galleryTotals = galleryTotals.toMap(),
        aliases = aliases,
    )
}

/** One scene of the device's index as the neighbour signal sees it. */
class AITagNeighbor(val id: String, val tagIds: List<String>, val performerIds: List<String>, val studioId: String?, val date: String?)

private fun HashMap<String, Int>.bump(key: String, by: Int = 1) { this[key] = (this[key] ?: 0) + by }

/** Scoring, local updates and storage helpers of the manager as pure functions. */
object AITagStatsMath {
    /**
     * 5: scenes and images are counted apart ([AITagKindStats]), a gallery counts with at most
     * [GALLERY_IMAGE_CAP] images, and co-occurrence keeps the strongest associations instead of
     * the most frequent partners. 6: tags that rule each other out and tag aliases.
     */
    const val MODEL_VERSION = 6
    /** One "Ignore Tag" is the answer, not a vote. */
    const val DISMISS_STRIKES = 1
    /** Co-occurrence is only kept for the strongest partners of a tag. */
    const val PARTNERS_PER_TAG = 40
    /** Images of one gallery that count as observations of their own. */
    const val GALLERY_IMAGE_CAP = 25
    /** Fewer, larger pages: the build is dominated by round trips. */
    const val PAGE_SIZE = 500
    /** Statistics older than this are rebuilt on app start (12 h). */
    const val STALE_AFTER_MS = 12L * 60 * 60 * 1000
    /** Seconds between 1970-01-01 and Swift's reference date 2001-01-01. */
    const val REFERENCE_DATE_OFFSET = 978_307_200.0

    // Scoring. A tag starts at its base rate in the library; every signal moves it by how far
    // its own rate lies from that base rate, in log-odds. The numbers below are first settings,
    // to be tuned with the leave-one-out measurement (`AITagEvaluationTest`).

    /** What the other kind's counts are worth: a scene is scored on scenes, images help a little. */
    const val OTHER_KIND_WEIGHT = 0.25
    /** Half an imaginary item with and without the tag: no base rate is 0 or 1. */
    const val PRIOR_SMOOTHING = 0.5
    /** Imaginary items at the base rate added to a scope: one of one item is not a certainty. */
    const val PERFORMER_STRENGTH = 4.0
    const val GALLERY_STRENGTH = 2.0
    const val STUDIO_STRENGTH = 6.0
    const val RELATED_STRENGTH = 4.0
    /**
     * Items a scope's count must lie from the count chance alone would give before its rate
     * counts in full: two scenes with a tag where one was to be expected say little, and so do
     * none where one was to be expected.
     */
    const val SURPRISE_SCALE = 1.5
    /** Within a group the strongest signal counts fully, each further one half of the one before. */
    const val FURTHER_SIGNAL = 0.5
    /** Across groups: what a further group adds to the strongest one, each a quarter of the one before. */
    const val FURTHER_GROUP = 0.25
    /** One group cannot rule a tag out or in on its own. */
    const val MIN_GROUP_SHIFT = -2.0
    const val MAX_GROUP_SHIFT = 5.0
    /** A tag's name or alias in the item's title, and a tag on one of the scene's markers. */
    const val TITLE_SHIFT = 4.0
    const val MARKER_SHIFT = 3.0
    /** A tag the item carries rules this one out ([exclusions]). */
    const val EXCLUDED_SHIFT = -3.0
    /** Two tags rule each other out when chance would bring them together this often … */
    const val EXCLUSION_MIN_EXPECTED = 10.0
    /** … and they meet at most this share of it. */
    const val EXCLUSION_MAX_SHARE = 0.05
    /** The scenes closest to the item that vote on its tags, and what they count against the base rate. */
    const val NEIGHBORS = 12
    const val NEIGHBOR_STRENGTH = 3.0
    /** A scene must be at least this close: one shared performer, or as much in studio, date and tags. */
    const val NEIGHBOR_MIN_SIMILARITY = 2.0
    /** Below this a tag is not shown. */
    const val MIN_CONFIDENCE = 0.03
    /** From here a tag is shown even when nothing about the item raises it over its base rate. */
    const val LIKELY = 0.5
    /** Below [LIKELY] a tag must be this much more likely here than in the library. */
    const val MIN_LIFT = 1.25

    fun nowReferenceSeconds(nowMillis: Long = System.currentTimeMillis()): Double = nowMillis / 1000.0 - REFERENCE_DATE_OFFSET

    /**
     * Keeps the partners a tag is associated with, not the ones it merely meets often: seen
     * together at least twice and more often than chance (lift over 1), ranked by
     * `count · ln(lift)`, at most [limit] per tag. A tag on most of the library is every tag's
     * most frequent partner and says nothing about it.
     */
    fun trimPairs(
        pairs: Map<String, Map<String, Int>>,
        tagTotals: Map<String, Int>,
        itemCount: Int,
        limit: Int = PARTNERS_PER_TAG,
    ): Map<String, Map<String, Int>> {
        val out = LinkedHashMap<String, Map<String, Int>>()
        if (itemCount <= 0) return out
        for ((tagId, partners) in pairs) {
            val own = tagTotals[tagId]?.takeIf { it > 0 } ?: continue
            val kept = partners.entries.mapNotNull { (partner, count) ->
                if (count < 2) return@mapNotNull null
                val other = tagTotals[partner]?.takeIf { it > 0 } ?: return@mapNotNull null
                val together = count.toLong() * itemCount
                val byChance = own.toLong() * other
                if (together <= byChance) null
                else Triple(partner, count, count * kotlin.math.ln(together.toDouble() / byChance))
            }
                .sortedWith(compareByDescending<Triple<String, Int, Double>> { it.third }.thenBy { it.first })
                .take(limit)
            if (kept.isNotEmpty()) out[tagId] = kept.associate { it.first to it.second }
        }
        return out
    }

    /**
     * Tags that rule each other out: both frequent enough that chance alone would put them on
     * [EXCLUSION_MIN_EXPECTED] items together, yet they meet on at most [EXCLUSION_MAX_SHARE] of
     * that ("Solo" and "Threesome", two hair colours). [pairs] is the untrimmed matrix.
     */
    fun exclusions(pairs: Map<String, Map<String, Int>>, tagTotals: Map<String, Int>, itemCount: Int, limit: Int = PARTNERS_PER_TAG): Map<String, List<String>> {
        if (itemCount <= 0) return emptyMap()
        val byFrequency = tagTotals.entries.filter { it.value > 0 }.sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key })
        val needed = EXCLUSION_MIN_EXPECTED * itemCount
        val out = LinkedHashMap<String, List<String>>()
        for ((tagId, own) in byFrequency) {
            val partners = pairs[tagId]
            val found = ArrayList<String>()
            for ((other, total) in byFrequency) {
                // Sorted by frequency: no later tag reaches the expected count either.
                if (own.toDouble() * total < needed) break
                if (other == tagId) continue
                val expected = own.toDouble() * total / itemCount
                if ((partners?.get(other) ?: 0) <= expected * EXCLUSION_MAX_SHARE) found += other
                if (found.size >= limit) break
            }
            if (found.isNotEmpty()) out[tagId] = found
        }
        return out
    }

    /** Lower-case words of a text: letters and digits, everything else separates. */
    fun words(text: String): List<String> = text.lowercase().split(wordBreak).filter { it.isNotEmpty() }
    private val wordBreak = Regex("[^\\p{L}\\p{N}]+")

    /**
     * Every tag name and alias as its words joined by a space → tag id, for [titleMatches].
     * A single character is no name to look for, and a phrase two tags share belongs to neither.
     */
    fun phraseIndex(tags: List<Tag>, aliases: Map<String, List<String>>): Map<String, String> {
        val out = HashMap<String, String>()
        val shared = HashSet<String>()
        for (tag in tags) {
            for (name in listOf(tag.name) + aliases[tag.id].orEmpty()) {
                val phrase = words(name).joinToString(" ")
                if (phrase.length < 2) continue
                val owner = out[phrase]
                if (owner == null) out[phrase] = tag.id else if (owner != tag.id) shared += phrase
            }
        }
        shared.forEach { out.remove(it) }
        return out
    }

    /** The tags whose name or alias stands in [title] as whole words. */
    fun titleMatches(title: String?, phrases: Map<String, String>): Set<String> {
        if (title.isNullOrBlank() || phrases.isEmpty()) return emptySet()
        val w = words(title)
        val out = HashSet<String>()
        for (start in w.indices) {
            val phrase = StringBuilder()
            for (end in start until minOf(w.size, start + 5)) {
                if (end > start) phrase.append(' ')
                phrase.append(w[end])
                phrases[phrase.toString()]?.let { out += it }
            }
        }
        return out
    }

    /**
     * What the scenes closest to the item carry, as one scope: the [NEIGHBORS] nearest by shared
     * performers, studio, date (one shoot) and rare tags in common, each counting by how close it
     * is. Returns tag id → weighted count and the weighted number of neighbours, or null without
     * any scene close enough.
     */
    fun neighborVotes(scenes: List<AITagNeighbor>, target: AITagTarget, tagTotals: Map<String, Int>, itemCount: Int): Pair<Map<String, Double>, Double>? {
        if (target.kind != AITagTarget.Kind.Scene || scenes.isEmpty()) return null
        val performers = target.performerIds.toSet()
        val tags = target.tags.map { it.id }.toSet()
        if (performers.isEmpty() && tags.isEmpty() && target.studioId == null) return null
        val logItems = kotlin.math.ln(maxOf(2, itemCount).toDouble())
        fun rarity(tagId: String): Double {
            val carried = maxOf(1, tagTotals[tagId] ?: 1)
            if (carried >= itemCount) return 0.15
            return (kotlin.math.ln(itemCount.toDouble() / carried) / logItems).coerceIn(0.15, 1.0)
        }
        val rarityById = tags.associateWith { rarity(it) }
        val date = target.date?.takeIf { it.isNotBlank() }

        val close = ArrayList<Pair<AITagNeighbor, Double>>()
        for (scene in scenes) {
            if (scene.id == target.entityId || scene.tagIds.isEmpty()) continue
            val shared = scene.performerIds.count { it in performers }
            val sameStudio = target.studioId != null && scene.studioId == target.studioId
            var similarity = 2.0 * minOf(shared, 2) + (if (sameStudio) 1.0 else 0.0)
            for (tagId in scene.tagIds) similarity += 1.5 * (rarityById[tagId] ?: 0.0)
            // Same day with a performer or the studio in common: most likely one shoot.
            if (date != null && scene.date == date && (shared > 0 || sameStudio)) similarity += 2.0
            if (similarity >= NEIGHBOR_MIN_SIMILARITY) close += scene to similarity
        }
        if (close.isEmpty()) return null
        val nearest = close.sortedWith(compareByDescending<Pair<AITagNeighbor, Double>> { it.second }.thenBy { it.first.id }).take(NEIGHBORS)
        val top = nearest.first().second
        val counts = HashMap<String, Double>()
        var total = 0.0
        for ((scene, similarity) in nearest) {
            val weight = similarity / top
            total += weight
            for (tagId in scene.tagIds) counts[tagId] = (counts[tagId] ?: 0.0) + weight
        }
        return counts to total
    }

    private fun logit(p: Double): Double {
        val q = p.coerceIn(1e-6, 1 - 1e-6)
        return kotlin.math.ln(q / (1 - q))
    }

    private fun sigmoid(x: Double): Double = 1 / (1 + kotlin.math.exp(-x))

    /** One scope of the item (a performer, a gallery, the studio, a tag it carries). */
    private class Scope(val counts: Map<String, Double>, val total: Double)

    /**
     * iOS: `suggestions(for:)` — ranked suggestions for one item, excluding tags it already has and
     * dismissed ones.
     *
     * Each tag starts at its base rate in the library (the item's own kind, the other kind
     * counting [OTHER_KIND_WEIGHT]). Four groups of signals move it: the item's performers, its
     * galleries, its studio and the tags it carries. A signal is the tag's rate in that scope,
     * pulled toward the base rate while the scope is small, and it moves the tag by the distance
     * between the two in log-odds, counted in full only when the scope's count is clearly off
     * what chance would give ([SURPRISE_SCALE]): a tag as frequent for this performer as
     * everywhere says nothing, a rare tag the performer often has says a lot, and a tag a
     * performer with many items never has is held back. Groups that agree are damped
     * ([FURTHER_GROUP]). The result is a probability; shown is what is likely ([LIKELY]) or
     * clearly more likely here than usual ([MIN_LIFT]), most likely first, at most
     * [maxSuggestions]. The list can be shorter, or empty.
     */
    fun suggest(
        model: AITagStatsModel,
        target: AITagTarget,
        dismissals: Map<String, Int> = emptyMap(),
        maxSuggestions: Int = 8,
        tagsById: Map<String, Tag> = model.tags.associateBy { it.id },
        /** Scenes of the device's index, for the neighbour signal (scene targets only). */
        neighbors: List<AITagNeighbor> = emptyList(),
        /** [phraseIndex] of the model; null builds it here. */
        phrases: Map<String, String>? = null,
    ): List<AITagSuggestion> {
        val existing = target.tags.map { it.id }.toSet()
        val isImage = target.kind == AITagTarget.Kind.Image
        val own = if (isImage) model.images else model.scenes
        val other = if (isImage) model.scenes else model.images
        val items = own.itemCount + OTHER_KIND_WEIGHT * other.itemCount

        fun scope(ownCounts: Map<String, Int>?, ownTotal: Int?, otherCounts: Map<String, Int>?, otherTotal: Int?): Scope? {
            val total = (ownTotal ?: 0) + OTHER_KIND_WEIGHT * (otherTotal ?: 0)
            if (total <= 0) return null
            val counts = HashMap<String, Double>()
            ownCounts?.forEach { (tagId, count) -> counts[tagId] = count.toDouble() }
            otherCounts?.forEach { (tagId, count) -> counts[tagId] = (counts[tagId] ?: 0.0) + OTHER_KIND_WEIGHT * count }
            return Scope(counts, total)
        }

        val performers = target.performerIds.distinct().mapNotNull { p ->
            scope(own.performerCounts[p], own.performerTotals[p], other.performerCounts[p], other.performerTotals[p])
        }
        // The gallery — usually one shoot, counted with every item.
        val galleries = target.galleryIds.distinct().mapNotNull { g -> scope(model.galleryCounts[g], model.galleryTotals[g], null, null) }
        val studio = listOfNotNull(target.studioId?.let { s ->
            scope(own.studioCounts[s], own.studioTotals[s], other.studioCounts[s], other.studioTotals[s])
        })
        // Tags that go with the ones this item already has: the only signal about the item itself.
        val related = existing.mapNotNull { t -> scope(own.pairCounts[t], own.tagTotals[t], other.pairCounts[t], other.tagTotals[t]) }

        /**
         * The group's shift in log-odds. A tag is right for the item when any scope of the group
         * speaks for it (one of two performers), so the strongest counts fully and further
         * supporting ones add less; scopes that speak against it only count when none supports it.
         * [knownOnly]: a scope without the tag knows nothing about it (trimmed co-occurrence).
         */
        fun shift(scopes: List<Scope>, strength: Double, tagId: String, base: Double, baseLogit: Double, knownOnly: Boolean = false): Double {
            val deltas = scopes.mapNotNull { s ->
                val count = s.counts[tagId] ?: if (knownOnly) return@mapNotNull null else 0.0
                // A count close to what chance alone would give says little, whatever the rate.
                val surprise = 1 - kotlin.math.exp(-kotlin.math.abs(count - s.total * base) / SURPRISE_SCALE)
                (logit((count + strength * base) / (s.total + strength)) - baseLogit) * surprise
            }.sortedDescending()
            val best = deltas.firstOrNull() ?: return 0.0
            if (best <= 0) return maxOf(best, MIN_GROUP_SHIFT)
            var sum = 0.0
            var factor = 1.0
            for (delta in deltas) {
                if (delta <= 0) break
                sum += delta * factor
                factor *= FURTHER_SIGNAL
            }
            return minOf(sum, MAX_GROUP_SHIFT)
        }

        // What the item says about itself.
        val inTitle = titleMatches(target.title, phrases ?: phraseIndex(model.tags, model.aliases))
        val onMarkers = if (target.kind == AITagTarget.Kind.Scene) target.markerTagIds.toSet() else emptySet()
        val similar = listOfNotNull(neighborVotes(neighbors, target, own.tagTotals, own.itemCount)?.let { Scope(it.first, it.second) })
        val excluded = HashSet<String>()
        for (t in existing) own.excludes[t]?.let { excluded += it }

        val candidates = HashSet<String>()
        candidates += inTitle
        candidates += onMarkers
        for (s in similar) candidates += s.counts.keys
        for (s in performers) candidates += s.counts.keys
        for (s in galleries) candidates += s.counts.keys
        for (s in studio) candidates += s.counts.keys
        for (s in related) candidates += s.counts.keys

        val out = ArrayList<AITagSuggestion>()
        for (tagId in candidates) {
            if (tagId in existing) continue
            if ((dismissals[tagId] ?: 0) >= DISMISS_STRIKES) continue
            val tag = tagsById[tagId] ?: continue
            val carried = (own.tagTotals[tagId] ?: 0) + OTHER_KIND_WEIGHT * (other.tagTotals[tagId] ?: 0)
            val base = ((carried + PRIOR_SMOOTHING) / (items + 2 * PRIOR_SMOOTHING)).coerceIn(1e-6, 1 - 1e-6)
            val baseLogit = logit(base)

            val shifts = ArrayList<Pair<AITagSuggestion.Source, Double>>(4)
            if (performers.isNotEmpty()) shifts += AITagSuggestion.Source.Performer to shift(performers, PERFORMER_STRENGTH, tagId, base, baseLogit)
            if (galleries.isNotEmpty()) shifts += AITagSuggestion.Source.Gallery to shift(galleries, GALLERY_STRENGTH, tagId, base, baseLogit)
            if (studio.isNotEmpty()) shifts += AITagSuggestion.Source.Studio to shift(studio, STUDIO_STRENGTH, tagId, base, baseLogit)
            if (related.isNotEmpty()) shifts += AITagSuggestion.Source.Related to shift(related, RELATED_STRENGTH, tagId, base, baseLogit, knownOnly = true)
            if (similar.isNotEmpty()) shifts += AITagSuggestion.Source.Similar to shift(similar, NEIGHBOR_STRENGTH, tagId, base, baseLogit)
            if (tagId in inTitle) shifts += AITagSuggestion.Source.Title to TITLE_SHIFT
            if (tagId in onMarkers) shifts += AITagSuggestion.Source.Marker to MARKER_SHIFT
            val ruledOut = if (tagId in excluded) EXCLUDED_SHIFT else 0.0

            // The groups often say the same thing twice (a performer's tags also go together), so
            // they do not simply add up: the strongest counts fully, each further one less.
            fun damped(values: List<Double>): Double {
                var sum = 0.0
                var factor = 1.0
                for (value in values) {
                    sum += value * factor
                    factor *= FURTHER_GROUP
                }
                return sum
            }
            val total = damped(shifts.map { it.second }.filter { it > 0 }.sortedDescending()) +
                damped((shifts.map { it.second } + ruledOut).filter { it < 0 }.sorted())
            val confidence = sigmoid(baseLogit + total)
            if (confidence < MIN_CONFIDENCE) continue
            if (confidence < LIKELY && confidence < base * MIN_LIFT) continue
            // The group that speaks most for the tag names the source (first one on a tie).
            val source = shifts.maxByOrNull { it.second }?.first ?: continue
            out += AITagSuggestion(tag, confidence, source)
        }
        return out
            .sortedWith(compareByDescending<AITagSuggestion> { it.confidence }.thenBy { it.tag.id })
            .take(maxOf(1, maxSuggestions))
    }

    /**
     * iOS: `relatedTagWeights(for:)` — how strongly other tags go with [tagIds] on scenes, 0…1.
     * Both readers (Similar Scenes, For You) rank scenes, so the scene counts are used.
     */
    fun relatedTagWeights(model: AITagStatsModel?, tagIds: List<String>): Map<String, Double> {
        if (model == null) return emptyMap()
        val weights = HashMap<String, Double>()
        for (tagId in tagIds) {
            val partners = model.scenes.pairCounts[tagId] ?: continue
            val total = (model.scenes.tagTotals[tagId] ?: 0).toDouble()
            if (total <= 0) continue
            for ((partner, count) in partners) {
                if (partner in tagIds) continue
                val share = minOf(1.0, count / total)
                weights[partner] = maxOf(weights[partner] ?: 0.0, share)
            }
        }
        return weights
    }

    /** iOS: `performerTagCounts(for:)` — strongest count (scenes and images) among the item's performers. */
    fun performerTagCounts(model: AITagStatsModel?, target: AITagTarget): Map<String, Int> {
        if (model == null) return emptyMap()
        val counts = HashMap<String, Int>()
        for (p in target.performerIds) {
            val own = HashMap<String, Int>()
            model.scenes.performerCounts[p]?.forEach { (tagId, count) -> own[tagId] = count }
            model.images.performerCounts[p]?.forEach { (tagId, count) -> own[tagId] = (own[tagId] ?: 0) + count }
            for ((tagId, count) in own) counts[tagId] = maxOf(counts[tagId] ?: 0, count)
        }
        return counts
    }

    /** Adds and removes tags in the counts of the scopes [ids]; [itemDelta] moves their totals. */
    private fun bump(
        counts: Map<String, Map<String, Int>>,
        totals: Map<String, Int>,
        ids: List<String>,
        added: Set<String>,
        removed: Set<String>,
        itemDelta: Int,
    ): Pair<Map<String, Map<String, Int>>, Map<String, Int>> {
        if (ids.isEmpty()) return counts to totals
        val c = counts.toMutableMap()
        val t = totals.toMutableMap()
        for (id in ids) {
            if (itemDelta != 0) t[id] = maxOf(0, (t[id] ?: 0) + itemDelta)
            val scope = (c[id] ?: emptyMap()).toMutableMap()
            for (tagId in added) scope[tagId] = (scope[tagId] ?: 0) + 1
            for (tagId in removed) scope[tagId] = maxOf(0, (scope[tagId] ?: 0) - 1)
            c[id] = scope.filterValues { it > 0 }
        }
        return c to t
    }

    /** One item's tag change in the counts of its kind. */
    private fun updateKind(kind: AITagKindStats, target: AITagTarget, oldIds: Set<String>, newIds: Set<String>, itemDelta: Int): AITagKindStats {
        val added = newIds - oldIds
        val removed = oldIds - newIds
        val (pc, pt) = bump(kind.performerCounts, kind.performerTotals, target.performerIds, added, removed, itemDelta)
        val (sc, st) = bump(kind.studioCounts, kind.studioTotals, listOfNotNull(target.studioId), added, removed, itemDelta)

        val totals = kind.tagTotals.toMutableMap()
        for (tagId in added) totals[tagId] = (totals[tagId] ?: 0) + 1
        for (tagId in removed) totals[tagId] = maxOf(0, (totals[tagId] ?: 0) - 1)

        // Co-occurrence: a pair counts while the item carries both tags.
        val pairs = kind.pairCounts.toMutableMap()
        for (lhs in oldIds + newIds) {
            var partners: MutableMap<String, Int>? = null
            for (rhs in oldIds + newIds) {
                if (rhs == lhs) continue
                val was = lhs in oldIds && rhs in oldIds
                val now = lhs in newIds && rhs in newIds
                if (was == now) continue
                val map = partners ?: (pairs[lhs] ?: emptyMap()).toMutableMap().also { partners = it }
                val value = maxOf(0, (map[rhs] ?: 0) + (if (now) 1 else -1))
                if (value == 0) map.remove(rhs) else map[rhs] = value
            }
            partners?.let { if (it.isEmpty()) pairs.remove(lhs) else pairs[lhs] = it }
        }

        return kind.copy(
            itemCount = maxOf(0, kind.itemCount + itemDelta),
            performerCounts = pc, performerTotals = pt,
            studioCounts = sc, studioTotals = st,
            pairCounts = pairs, tagTotals = totals,
        )
    }

    /**
     * iOS: `applyLocalUpdate(target:newTags:)` — folds one tag change into the model. Returns
     * null when nothing changed.
     *
     * [countsInKind]: whether the item is one of those counted in its kind's statistics. The
     * build knows it (an image beyond its gallery's cap is not); null takes the gallery's size
     * as the answer, which is close enough until the next build.
     */
    fun applyLocalUpdate(model: AITagStatsModel, target: AITagTarget, newTags: List<Tag>, countsInKind: Boolean? = null): AITagStatsModel? {
        val oldIds = target.tags.map { it.id }.toSet()
        val newIds = newTags.map { it.id }.toSet()
        val added = newIds - oldIds
        val removed = oldIds - newIds
        if (added.isEmpty() && removed.isEmpty()) return null

        var m = model
        // Markers are no items in the build, they only affect the vocabulary.
        if (target.kind != AITagTarget.Kind.Marker) {
            // The build only counts items that carry at least one tag.
            val itemDelta = (if (newIds.isNotEmpty()) 1 else 0) - (if (oldIds.isNotEmpty()) 1 else 0)
            val isImage = target.kind == AITagTarget.Kind.Image
            val inKind = countsInKind
                ?: (!isImage || target.galleryIds.firstOrNull()?.let { (model.galleryTotals[it] ?: 0) <= GALLERY_IMAGE_CAP } ?: true)
            val (gc, gt) = bump(m.galleryCounts, m.galleryTotals, target.galleryIds, added, removed, itemDelta)
            m = m.copy(galleryCounts = gc, galleryTotals = gt, itemCount = maxOf(0, m.itemCount + itemDelta))
            if (inKind) {
                m = if (isImage) m.copy(images = updateKind(m.images, target, oldIds, newIds, itemDelta))
                else m.copy(scenes = updateKind(m.scenes, target, oldIds, newIds, itemDelta))
            }
        }

        // A tag created from the picker is not in the captured vocabulary yet.
        val known = m.tags.map { it.id }.toMutableSet()
        val extra = newTags.filter { known.add(it.id) }
        if (extra.isNotEmpty()) m = m.copy(tags = m.tags + extra)
        return m
    }

    /**
     * iOS: `applyBulkToModel` — every item of that scope now carries the tag. The library-wide
     * totals can only be approximated until the next build.
     */
    fun applyBulk(model: AITagStatsModel, plan: AITagBulkPlan, target: AITagTarget): AITagStatsModel {
        val tagId = plan.tag.id
        var m = model
        when (plan.scope) {
            AITagBulkScope.Gallery -> {
                val gc = m.galleryCounts.toMutableMap()
                for (g in target.galleryIds) {
                    val total = m.galleryTotals[g] ?: continue
                    gc[g] = (gc[g] ?: emptyMap()) + (tagId to total)
                }
                m = m.copy(galleryCounts = gc)
            }
            AITagBulkScope.Performer -> {
                fun all(kind: AITagKindStats): AITagKindStats {
                    val pc = kind.performerCounts.toMutableMap()
                    for (p in target.performerIds) {
                        val total = kind.performerTotals[p] ?: continue
                        pc[p] = (pc[p] ?: emptyMap()) + (tagId to total)
                    }
                    return kind.copy(performerCounts = pc)
                }
                m = m.copy(scenes = all(m.scenes), images = all(m.images))
            }
        }
        fun atLeast(kind: AITagKindStats, count: Int): AITagKindStats =
            if (count <= 0) kind
            else kind.copy(tagTotals = kind.tagTotals + (tagId to minOf(maxOf(kind.tagTotals[tagId] ?: 0, count), maxOf(kind.itemCount, kind.tagTotals[tagId] ?: 0))))
        m = m.copy(scenes = atLeast(m.scenes, plan.sceneIds.size), images = atLeast(m.images, plan.imageIds.size))
        if (m.tags.none { it.id == tagId }) m = m.copy(tags = m.tags + plan.tag)
        return m
    }

    /**
     * iOS: `modelURL()` key — host and port rather than the config id, so re-adding a server
     * keeps its model: `"<host>:<port>"` split at non-alphanumerics, joined with `_`.
     */
    fun storageKey(host: String, port: String): String? {
        val h = host.trim().lowercase()
        if (h.isEmpty()) return null
        return "$h:$port".split(Regex("[^\\p{L}\\p{N}]+")).filter { it.isNotEmpty() }.joinToString("_")
    }

    private val json = kotlinx.serialization.json.Json {
        ignoreUnknownKeys = true
        coerceInputValues = true
        explicitNulls = false
        isLenient = true
        encodeDefaults = true
    }

    fun encode(model: AITagStatsModel): String = json.encodeToString(AITagStatsModel.serializer(), model)
    fun decode(text: String): AITagStatsModel? = runCatching { json.decodeFromString(AITagStatsModel.serializer(), text) }.getOrNull()

    private val dismissalsSerializer = MapSerializer(String.serializer(), Int.serializer())
    fun encodeDismissals(map: Map<String, Int>): String = json.encodeToString(dismissalsSerializer, map)
    fun decodeDismissals(text: String?): Map<String, Int> =
        text?.let { runCatching { json.decodeFromString(dismissalsSerializer, it) }.getOrNull() }.orEmpty()
}

// MARK: - Manager

/**
 * iOS: `AITagSuggestionManager.shared`. Settings keys identical (`ai_tags_enabled`,
 * `ai_tags_max_suggestions`, `ai_tags_dismissed` — the latter as a JSON string). Call [start] once
 * at app launch (server switches and the 12-hour refresh then follow by themselves) and
 * [ensureStatistics] when the app returns to the foreground.
 */
object AITagSuggestions {
    private const val KEY_ENABLED = "ai_tags_enabled"
    private const val KEY_MAX = "ai_tags_max_suggestions"
    private const val KEY_DISMISSED = "ai_tags_dismissed"

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    // MARK: Settings (kill switch — default OFF)

    private var enabledState by mutableStateOf(Prefs.bool(KEY_ENABLED))
    /** Master kill switch. */
    var isEnabled: Boolean
        get() = enabledState
        set(value) {
            enabledState = value
            Prefs.setBool(KEY_ENABLED, value)
            statisticsConsumerChanged()
        }

    private var maxState by mutableStateOf(Prefs.int(KEY_MAX, 8))
    /** How many suggestions the chip row shows at most (1…20 in Settings). */
    var maxSuggestions: Int
        get() = maxState
        set(value) { maxState = value; Prefs.setInt(KEY_MAX, value) }

    // MARK: Published state

    var state by mutableStateOf<AITagModelState>(AITagModelState.Idle); private set
    /** Epoch millis of the last build. */
    var lastBuiltAt by mutableStateOf<Long?>(null); private set
    var itemCount by mutableStateOf(0); private set
    private var dismissals by mutableStateOf(AITagStatsMath.decodeDismissals(Prefs.string(KEY_DISMISSED)))

    private val _events = MutableSharedFlow<AITagUpdateEvent>(extraBufferCapacity = 32)
    /** Tag writes and bulk applies, so open lists can patch themselves without a refetch. */
    val events: SharedFlow<AITagUpdateEvent> = _events.asSharedFlow()

    /** Available and allowed to run right now. */
    val isActive: Boolean get() = isEnabled && StashyPlus.isUnlocked && de.letzgo.stashy.data.ServerAccess.canEdit

    /** Someone consumes the statistics: tag suggestions or Similar Scenes. */
    val needsStatistics: Boolean get() = StashyPlus.isUnlocked && (isEnabled || SimilarScenes.isEnabled)

    val hasModel: Boolean get() = state is AITagModelState.Ready

    val buildProgress: Double get() = (state as? AITagModelState.Building)
        ?.takeIf { it.total > 0 }?.let { minOf(1.0, it.processed.toDouble() / it.total) } ?: 0.0

    // MARK: Private state

    private var model: AITagStatsModel? = null
    private var tagsById: Map<String, Tag> = emptyMap()
    /** Tag names and aliases for the title signal ([AITagStatsMath.phraseIndex]). */
    private var phrases: Map<String, String> = emptyMap()
    /** The scene index as the neighbour signal reads it, per index build. */
    private var neighborCache: Pair<Long, List<AITagNeighbor>>? = null
    private var buildJob: Job? = null
    private var persistJob: Job? = null
    private var didLoadFromDisk = false
    private var loadedKey: String? = null
    private var started = false
    private var suggestionCache = HashMap<String, List<AITagSuggestion>>()

    // MARK: - Lifecycle

    /** Observes server switches and keeps the statistics fresh (iOS notification observers). */
    fun start() {
        if (started) return
        started = true
        scope.launch {
            var first = true
            snapshotFlow { ServerConfigManager.activeConfig?.id }.distinctUntilChanged().collect {
                if (!first) handleServerChange()
                first = false
                ensureStatistics()
            }
        }
    }

    /** Each server keeps its own model; switching loads that server's model. */
    private fun handleServerChange() {
        cancelWork()
        model = null
        tagsById = emptyMap()
        suggestionCache.clear()
        didLoadFromDisk = false
        loadedKey = null
        lastBuiltAt = null
        itemCount = 0
        state = AITagModelState.Idle
        SimilarScenes.invalidate()
    }

    fun cancelWork() {
        persistJob?.cancel(); persistJob = null
        buildJob?.cancel(); buildJob = null
        if (state is AITagModelState.Building) state = restingState()
    }

    private fun restingState(): AITagModelState = model?.let { AITagModelState.Ready(it.itemCount) } ?: AITagModelState.Idle

    /** Reads the cached statistics — gated on stashy+ only (Similar Scenes reads them too). */
    suspend fun loadIfNeeded() {
        val key = modelKey()
        if (didLoadFromDisk && key != loadedKey) handleServerChange()
        if (didLoadFromDisk || !StashyPlus.isUnlocked) return
        val file = modelFile() ?: return
        didLoadFromDisk = true
        loadedKey = key
        state = AITagModelState.Loading
        val loaded = withContext(Dispatchers.IO) {
            runCatching { if (file.exists()) AITagStatsMath.decode(file.readText()) else null }.getOrNull()
        }
        if (loaded == null || loaded.version != AITagStatsMath.MODEL_VERSION) {
            if (loaded != null) withContext(Dispatchers.IO) { file.delete() }
            if (state is AITagModelState.Loading) state = AITagModelState.Idle
            return
        }
        apply(loaded)
    }

    private fun apply(loaded: AITagStatsModel) {
        model = loaded
        tagsById = loaded.tags.associateBy { it.id }
        phrases = AITagStatsMath.phraseIndex(loaded.tags, loaded.aliases)
        lastBuiltAt = loaded.builtAtMillis
        itemCount = loaded.itemCount
        suggestionCache.clear()
        state = AITagModelState.Ready(loaded.itemCount)
    }

    // MARK: - Building

    /** Switching a consumer on builds missing/stale statistics; the last one off deletes them. */
    fun statisticsConsumerChanged() {
        if (needsStatistics) scope.launch { ensureStatistics() } else deleteModel()
    }

    /** Builds when a consumer is on and there is no model yet or it is older than 12 hours. */
    suspend fun ensureStatistics() {
        if (!needsStatistics) return
        loadIfNeeded()
        if (state is AITagModelState.Building) return
        val built = lastBuiltAt
        if (built != null && hasModel && System.currentTimeMillis() - built < AITagStatsMath.STALE_AFTER_MS) return
        rebuild()
    }

    fun rebuild() {
        if (!needsStatistics || buildJob?.isActive == true) return
        buildJob = scope.launch { performBuild() }
    }

    fun deleteModel() {
        cancelWork()
        model = null
        tagsById = emptyMap()
        suggestionCache.clear()
        lastBuiltAt = null
        itemCount = 0
        state = AITagModelState.Idle
        modelFile()?.let { f -> scope.launch(Dispatchers.IO) { f.delete() } }
        sceneIndexFile()?.let { f -> scope.launch(Dispatchers.IO) { f.delete() } }
        sceneIndexCache = null
        sceneIndexLoadedFor = null
    }

    private suspend fun performBuild() {
        state = AITagModelState.Building(0, 0)
        val tags = try {
            fetchAllTags()
        } catch (e: CancellationException) {
            state = restingState(); throw e
        } catch (e: Exception) {
            state = AITagModelState.Failed(tr(R.string.error_read_tag_list))
            return
        }
        // Aliases let a tag be found in a title; without them the names alone are used.
        val aliases = try {
            fetchAliases()
        } catch (e: CancellationException) {
            state = restingState(); throw e
        } catch (e: Exception) {
            emptyMap()
        }
        val builder = AITagStatsBuilder()
        val index = IndexCollector()
        var processed = 0
        var counted = 0
        var expected = 0
        try {
            // Scenes first: in most libraries they carry the richer vocabulary.
            for (source in listOf("scenes", "images")) {
                var page = 1
                while (true) {
                    coroutineContext.ensureActive()
                    val batch = try {
                        fetchStatsPage(source, page, if (source == "scenes") index else null)
                    } catch (e: CancellationException) {
                        throw e
                    } catch (e: Exception) {
                        break
                    }
                    if (page == 1) expected += batch.second
                    if (batch.first.isEmpty()) break
                    batch.first.forEach { if (builder.absorb(it) != AITagAbsorbed.Skipped) counted += 1 }
                    processed += batch.first.size
                    state = AITagModelState.Building(processed, maxOf(expected, processed))
                    if (batch.first.size < AITagStatsMath.PAGE_SIZE) break
                    page += 1
                }
            }
        } catch (e: CancellationException) {
            state = restingState(); throw e
        }
        if (processed <= 0) {
            state = AITagModelState.Failed(tr(R.string.empty_tagged_scenes_or_images_found))
            return
        }
        val built = builder.build(tags, counted, AITagStatsMath.nowReferenceSeconds(), aliases = aliases)
        loadedKey = modelKey()
        didLoadFromDisk = true
        apply(built)
        persist(built)
        val sceneIndex = index.build(System.currentTimeMillis())
        sceneIndexCache = sceneIndex
        sceneIndexLoadedFor = sceneIndexFile()?.path
        persistSceneIndex(sceneIndex)
        // A new index: For You's next list reads it, and a row still waiting gets its list now.
        SceneRecommendations.onSceneIndexChanged()
    }

    // MARK: - Local scene index (For You)

    private class IndexCollector {
        val entries = mutableListOf<LocalSceneIndex.Entry>()
        val performerNames = HashMap<String, String>()
        val studioNames = HashMap<String, String>()
        val tagNames = HashMap<String, String>()
        fun build(builtAt: Long) = LocalSceneIndex(builtAt, entries.toList(), performerNames, studioNames, tagNames)
    }

    private var sceneIndexCache: LocalSceneIndex? = null
    private var sceneIndexLoadedFor: String? = null

    /** The per-scene index written by the last statistics build, or null before the first one. */
    suspend fun sceneIndex(): LocalSceneIndex? {
        val file = sceneIndexFile() ?: return null
        if (sceneIndexLoadedFor == file.path) sceneIndexCache?.let { return it }
        val loaded = withContext(Dispatchers.IO) {
            runCatching { if (file.exists()) de.letzgo.stashy.data.Json.decodeFromString(LocalSceneIndex.serializer(), file.readText()) else null }.getOrNull()
        }
        sceneIndexCache = loaded
        sceneIndexLoadedFor = file.path
        return loaded
    }

    /**
     * iOS `waitForSceneIndex`: the scene index, waiting for a statistics build that is running
     * (or starting one when none exists yet) — right after an update the first build takes a while.
     */
    suspend fun waitForSceneIndex(timeoutMs: Long = 300_000): LocalSceneIndex? {
        sceneIndex()?.takeIf { it.scenes.isNotEmpty() }?.let { return it }
        ensureStatistics()
        val deadline = System.currentTimeMillis() + timeoutMs
        while (System.currentTimeMillis() < deadline && state is AITagModelState.Building) delay(500)
        return sceneIndex()
    }

    /** iOS `noteLocalPlay`: a play from this app goes into the index at once. */
    fun noteLocalPlay(sceneId: String) {
        val index = sceneIndexCache ?: return
        val position = index.scenes.indexOfFirst { it.id == sceneId }.takeIf { it >= 0 } ?: return
        val updated = index.copy(scenes = index.scenes.toMutableList().also { it[position] = it[position].playedNow(System.currentTimeMillis()) })
        sceneIndexCache = updated
        persistSceneIndex(updated)
    }

    private fun sceneIndexFile(): File? = modelFile()?.let { File(it.parentFile, it.nameWithoutExtension + ".scenes.json") }

    private fun persistSceneIndex(index: LocalSceneIndex) {
        val file = sceneIndexFile() ?: return
        scope.launch(Dispatchers.IO) {
            runCatching {
                file.parentFile?.mkdirs()
                val tmp = File(file.parentFile, file.name + ".tmp")
                tmp.writeText(de.letzgo.stashy.data.Json.encodeToString(LocalSceneIndex.serializer(), index))
                if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
            }
        }
    }

    private fun persist(built: AITagStatsModel) {
        val file = modelFile() ?: return
        scope.launch(Dispatchers.IO) {
            runCatching {
                file.parentFile?.mkdirs()
                val tmp = File(file.parentFile, file.name + ".tmp")
                tmp.writeText(AITagStatsMath.encode(built))
                if (!tmp.renameTo(file)) { file.delete(); tmp.renameTo(file) }
            }
        }
    }

    /** A short idle window collapses a tagging spree into one save. */
    private fun schedulePersist() {
        persistJob?.cancel()
        persistJob = scope.launch {
            delay(10_000)
            model?.let { persist(it) }
        }
    }

    // MARK: - Suggestions

    /** Cached suggestions for a target; tags it meanwhile carries are dropped. */
    fun cachedSuggestions(target: AITagTarget): List<AITagSuggestion>? {
        val cached = suggestionCache[target.id] ?: return null
        val existing = target.tags.map { it.id }.toSet()
        return cached.filter { it.tag.id !in existing }
    }

    /** Ranked suggestions for one item. Pure lookups in the local model. */
    suspend fun suggestions(target: AITagTarget, forceRefresh: Boolean = false): List<AITagSuggestion> {
        if (!isActive) return emptyList()
        if (!forceRefresh) cachedSuggestions(target)?.let { return it }
        loadIfNeeded()
        val m = model ?: return emptyList()
        val neighbors = if (target.kind == AITagTarget.Kind.Scene) neighborScenes() else emptyList()
        val dismissed = dismissals
        val limit = maxSuggestions
        val known = tagsById
        val names = phrases
        // With the neighbour signal a scene is compared with the whole index: off the main thread.
        val result = withContext(Dispatchers.Default) { AITagStatsMath.suggest(m, target, dismissed, limit, known, neighbors, names) }
        suggestionCache[target.id] = result
        return result
    }

    private suspend fun neighborScenes(): List<AITagNeighbor> {
        val index = sceneIndex() ?: return emptyList()
        neighborCache?.takeIf { it.first == index.builtAt }?.let { return it.second }
        val scenes = withContext(Dispatchers.Default) {
            index.scenes.map { AITagNeighbor(it.id, it.t, it.p, it.s, it.scene?.date) }
        }
        neighborCache = index.builtAt to scenes
        return scenes
    }

    /** The server's tag list as captured by the last build. */
    val vocabulary: List<Tag> get() = model?.tags.orEmpty()

    /** iOS: `relatedTagWeights(for:)` — empty while no statistics are built. */
    fun relatedTagWeights(tagIds: List<String>): Map<String, Double> = AITagStatsMath.relatedTagWeights(model, tagIds)

    fun performerTagCounts(target: AITagTarget): Map<String, Int> = AITagStatsMath.performerTagCounts(model, target)

    // MARK: - Dismissing

    /** Records a rejected tag; accepting it anywhere clears the record. */
    fun dismiss(suggestion: AITagSuggestion, target: AITagTarget) {
        dismissals = dismissals + (suggestion.tag.id to ((dismissals[suggestion.tag.id] ?: 0) + 1))
        Prefs.setString(KEY_DISMISSED, AITagStatsMath.encodeDismissals(dismissals))
        suggestionCache[target.id]?.let { cached -> suggestionCache[target.id] = cached.filter { it.tag.id != suggestion.tag.id } }
    }

    val dismissedTagCount: Int get() = dismissals.count { it.value >= AITagStatsMath.DISMISS_STRIKES }

    /** iOS `ignoredTagIds`: every ignored tag (Settings › Recommendations › Ignored Tags). */
    val ignoredTagIds: List<String> get() = dismissals.filter { it.value >= AITagStatsMath.DISMISS_STRIKES }.keys.toList()

    /** iOS `undismiss(tagId:)`: takes one tag off the ignore list; it can be suggested again at once. */
    fun undismiss(tagId: String) {
        if (tagId !in dismissals) return
        dismissals = dismissals - tagId
        if (dismissals.isEmpty()) Prefs.remove(KEY_DISMISSED)
        else Prefs.setString(KEY_DISMISSED, AITagStatsMath.encodeDismissals(dismissals))
        suggestionCache.clear()
    }

    /** iOS `knownTagName(_:)`: a tag's name from the last statistics build, null for one it never saw. */
    fun knownTagName(tagId: String): String? = tagsById[tagId]?.name

    fun resetDismissals() {
        dismissals = emptyMap()
        Prefs.remove(KEY_DISMISSED)
        suggestionCache.clear()
    }

    // MARK: - Accepting

    suspend fun accept(suggestion: AITagSuggestion, target: AITagTarget): List<Tag>? = accept(listOf(suggestion), target)

    /** Adds tags in one mutation. Returns the item's new tag list, or null on failure. */
    suspend fun accept(accepted: List<AITagSuggestion>, target: AITagTarget): List<Tag>? {
        val existingIds = target.tags.map { it.id }.toSet()
        val additions = accepted.map { it.tag }.filter { it.id !in existingIds }
        if (additions.isEmpty()) return target.tags
        val newTags = target.tags + additions
        if (!write(newTags, target)) return null
        val acceptedIds = additions.map { it.id }.toSet()
        dismissals = dismissals.filterKeys { it !in acceptedIds }
        Prefs.setString(KEY_DISMISSED, AITagStatsMath.encodeDismissals(dismissals))
        suggestionCache[target.id]?.let { cached -> suggestionCache[target.id] = cached.filter { it.tag.id !in acceptedIds } }
        return newTags
    }

    private val SCENE_UPDATE_TAGS = """
        mutation SceneUpdate(${'$'}input: SceneUpdateInput!) {
            sceneUpdate(input: ${'$'}input) { id tags { id name } }
        }
    """
    private val IMAGE_UPDATE_TAGS = """
        mutation ImageUpdate(${'$'}input: ImageUpdateInput!) {
            imageUpdate(input: ${'$'}input) { id tags { id name } }
        }
    """
    private val MARKER_UPDATE_TAGS = """
        mutation SceneMarkerUpdate(${'$'}input: SceneMarkerUpdateInput!) {
            sceneMarkerUpdate(input: ${'$'}input) { id tags { id name } primary_tag { id name } }
        }
    """

    /**
     * Writes a tag list to the entity the target stands for, folds the change into the local
     * statistics and broadcasts it via [events].
     */
    suspend fun write(tags: List<Tag>, target: AITagTarget): Boolean {
        val mutation = when (target.kind) {
            AITagTarget.Kind.Image -> IMAGE_UPDATE_TAGS
            AITagTarget.Kind.Scene -> SCENE_UPDATE_TAGS
            AITagTarget.Kind.Marker -> MARKER_UPDATE_TAGS
        }
        // The primary tag lives in its own field; repeating it in tag_ids would duplicate it.
        val tagIds = tags.map { it.id }.let { ids -> if (target.kind == AITagTarget.Kind.Marker) ids.filter { it != target.primaryTagId } else ids }
        try {
            GraphQL.data(mutation, vars("input" to mapOf("id" to target.entityId, "tag_ids" to tagIds)))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            return false
        }
        model?.let { m ->
            AITagStatsMath.applyLocalUpdate(m, target, tags)?.let { updated ->
                model = updated
                tagsById = updated.tags.associateBy { it.id }
                phrases = AITagStatsMath.phraseIndex(updated.tags, updated.aliases)
                itemCount = updated.itemCount
                suggestionCache.clear()
                schedulePersist()
            }
        }
        _events.tryEmit(AITagUpdateEvent.TagsUpdated(target.kind, target.entityId, tags))
        return true
    }

    // MARK: - Bulk actions

    private val IDS_IMAGES = """
        query BulkImageIds(${'$'}filter: FindFilterType, ${'$'}image_filter: ImageFilterType) {
            findImages(filter: ${'$'}filter, image_filter: ${'$'}image_filter) { count images { id } }
        }
    """
    private val IDS_SCENES = """
        query BulkSceneIds(${'$'}filter: FindFilterType, ${'$'}scene_filter: SceneFilterType) {
            findScenes(filter: ${'$'}filter, scene_filter: ${'$'}scene_filter) { count scenes { id } }
        }
    """
    private val BULK_IMAGE_ADD_TAGS = """
        mutation BulkImageUpdate(${'$'}input: BulkImageUpdateInput!) {
            bulkImageUpdate(input: ${'$'}input) { id }
        }
    """
    private val BULK_SCENE_ADD_TAGS = """
        mutation BulkSceneUpdate(${'$'}input: BulkSceneUpdateInput!) {
            bulkSceneUpdate(input: ${'$'}input) { id }
        }
    """

    /** Collects everything a bulk action would touch, so the user is asked with a real number. */
    suspend fun planBulkApply(tag: Tag, bulkScope: AITagBulkScope, target: AITagTarget): AITagBulkPlan? {
        val ids = if (bulkScope == AITagBulkScope.Gallery) target.galleryIds else target.performerIds
        if (ids.isEmpty()) return null
        val key = if (bulkScope == AITagBulkScope.Gallery) "galleries" else "performers"
        val filter = mapOf("per_page" to -1, "sort" to "id", "direction" to "ASC")
        val itemFilter = mapOf(key to mapOf("value" to ids, "modifier" to "INCLUDES"))
        val (images, scenes) = coroutineScope {
            val images = async { fetchIds(IDS_IMAGES, vars("filter" to filter, "image_filter" to itemFilter), "findImages", "images") }
            // A gallery holds images; scenes only match the performer scope.
            val scenes = async {
                if (bulkScope == AITagBulkScope.Performer) fetchIds(IDS_SCENES, vars("filter" to filter, "scene_filter" to itemFilter), "findScenes", "scenes")
                else emptyList()
            }
            images.await() to scenes.await()
        }
        val plan = AITagBulkPlan(bulkScope, tag, images, scenes)
        return if (plan.total > 0) plan else null
    }

    /** Adds the tag to everything the plan covers (mode ADD keeps existing tags). */
    suspend fun applyBulk(plan: AITagBulkPlan, target: AITagTarget): Boolean {
        var ok = true
        if (plan.imageIds.isNotEmpty()) ok = bulkAdd(plan.tag.id, plan.imageIds, BULK_IMAGE_ADD_TAGS) && ok
        if (plan.sceneIds.isNotEmpty()) ok = bulkAdd(plan.tag.id, plan.sceneIds, BULK_SCENE_ADD_TAGS) && ok
        if (!ok) return false
        model?.let { m ->
            val updated = AITagStatsMath.applyBulk(m, plan, target)
            model = updated
            tagsById = updated.tags.associateBy { it.id }
            suggestionCache.clear()
            schedulePersist()
        }
        _events.tryEmit(AITagUpdateEvent.BulkTagsApplied(plan.tag, plan.imageIds, plan.sceneIds))
        return true
    }

    private suspend fun bulkAdd(tagId: String, ids: List<String>, mutation: String): Boolean {
        // Chunked so a large gallery does not go out as one enormous request.
        for (chunk in ids.chunked(200)) {
            try {
                GraphQL.data(mutation, vars("input" to mapOf("ids" to chunk, "tag_ids" to mapOf("ids" to listOf(tagId), "mode" to "ADD"))))
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                return false
            }
        }
        return true
    }

    private suspend fun fetchIds(query: String, variables: kotlinx.serialization.json.JsonObject, field: String, list: String): List<String> = try {
        GraphQL.data(query, variables)[field].obj?.get(list).arr?.mapNotNull { it.obj?.get("id").stringOrNull }.orEmpty()
    } catch (e: CancellationException) {
        throw e
    } catch (e: Exception) {
        emptyList()
    }

    // MARK: - GraphQL

    /** Reads the whole library: `SceneListFields` without `stash_ids`, which nothing here shows. */
    private val STATS_SCENES = """
        query StatsScenes(${'$'}filter: FindFilterType, ${'$'}scene_filter: SceneFilterType) {
            findScenes(filter: ${'$'}filter, scene_filter: ${'$'}scene_filter) {
                count
                scenes {
                    id title code date organized resume_time play_count play_duration last_played_at o_counter rating100 created_at updated_at interactive
                    studio { id name image_path updated_at }
                    performers { id name birthdate updated_at }
                    tags { id name }
                    files { id path format width height duration video_codec audio_codec bit_rate frame_rate }
                    paths { screenshot preview stream webp vtt sprite funscript interactive_heatmap caption }
                    captions { language_code caption_type }
                    gallery_refs: galleries { id }
                }
            }
        }
    """
    private val STATS_IMAGES = """
        query StatsImages(${'$'}filter: FindFilterType, ${'$'}image_filter: ImageFilterType) {
            findImages(filter: ${'$'}filter, image_filter: ${'$'}image_filter) {
                count
                images { id tags { id name } performers { id } studio { id } galleries { id } }
            }
        }
    """

    @Serializable private data class StatsRef(val id: String, val name: String? = null)
    @Serializable private data class StatsFile(val duration: Double? = null)
    @Serializable private data class StatsItem(
        val id: String,
        val title: String? = null,
        val tags: List<StatsRef>? = null,
        val performers: List<StatsRef>? = null,
        val studio: StatsRef? = null,
        val galleries: List<StatsRef>? = null,
        /** Scenes send their galleries under this alias, so [Scene] does not try to read them. */
        val gallery_refs: List<StatsRef>? = null,
        // Scenes only: For You's local index.
        val play_count: Int? = null,
        val o_counter: Int? = null,
        val rating100: Int? = null,
        val last_played_at: String? = null,
        val play_duration: Double? = null,
        val files: List<StatsFile>? = null,
    )

    private suspend fun fetchAllTags(): List<Tag> {
        // The counts order and label the tag picker, which reuses this list.
        val data = GraphQL.data(
            "query TagVocabulary(${'$'}filter: FindFilterType) { findTags(filter: ${'$'}filter) { tags { id name scene_count image_count gallery_count scene_marker_count performer_count } } }",
            vars("filter" to mapOf("per_page" to -1, "sort" to "name", "direction" to "ASC")),
        )
        val list = data["findTags"].obj?.get("tags") ?: return emptyList()
        return GraphQL.decode(ListSerializer(Tag.serializer()), list)
    }

    private suspend fun fetchAliases(): Map<String, List<String>> {
        val data = GraphQL.data("query TagAliases(${'$'}filter: FindFilterType) { findTags(filter: ${'$'}filter) { tags { id aliases } } }",
            vars("filter" to mapOf("per_page" to -1)))
        val out = HashMap<String, List<String>>()
        for (row in data["findTags"].obj?.get("tags").arr.orEmpty()) {
            val id = row.obj?.get("id").stringOrNull ?: continue
            val names = row.obj?.get("aliases").arr?.mapNotNull { it.stringOrNull }.orEmpty()
            if (names.isNotEmpty()) out[id] = names
        }
        return out
    }

    /**
     * One page of the census: (items, total count). Scenes come all, tagged or not: the scene
     * index (For You, Similar Scenes, Forgotten Favorites) covers the whole library, and the
     * statistics skip an untagged one by themselves. Images are only read when tagged.
     */
    private suspend fun fetchStatsPage(source: String, page: Int, index: IndexCollector? = null): Pair<List<AITagStatsItem>, Int> {
        val filter = mapOf("page" to page, "per_page" to AITagStatsMath.PAGE_SIZE, "sort" to "id", "direction" to "ASC")
        val scopeFilter = mapOf("tag_count" to mapOf("value" to 0, "modifier" to "GREATER_THAN"))
        val (query, field, list, filterVar) = if (source == "scenes") listOf(STATS_SCENES, "findScenes", "scenes", "scene_filter")
        else listOf(STATS_IMAGES, "findImages", "images", "image_filter")
        val variables = if (source == "scenes") vars("filter" to filter) else vars("filter" to filter, filterVar to scopeFilter)
        val obj = GraphQL.data(query, variables)[field].obj
        val count = obj?.get("count").stringOrNull?.toIntOrNull() ?: 0
        val rows = (obj?.get(list) as? kotlinx.serialization.json.JsonArray).orEmpty()
        val items = rows.map { GraphQL.decode(StatsItem.serializer(), it) }
        if (index != null) for ((position, item) in items.withIndex()) {
            item.performers.orEmpty().forEach { p -> p.name?.let { index.performerNames[p.id] = it } }
            item.studio?.let { s -> s.name?.let { index.studioNames[s.id] = it } }
            item.tags.orEmpty().forEach { t -> t.name?.let { index.tagNames[t.id] = it } }
            index.entries += LocalSceneIndex.Entry(
                id = item.id, title = item.title,
                t = item.tags.orEmpty().map { it.id }, p = item.performers.orEmpty().map { it.id }, s = item.studio?.id,
                pc = item.play_count ?: 0, oc = item.o_counter ?: 0, r = item.rating100,
                lp = item.last_played_at?.let(OCountHeatmapBucketing::parseTimestamp)?.toEpochMilli(),
                pd = item.play_duration, d = item.files?.firstOrNull()?.duration,
                scene = runCatching { GraphQL.decode(Scene.serializer(), rows[position]) }.getOrNull(),
            )
        }
        return items.map { item ->
            AITagStatsItem(
                tagIds = item.tags.orEmpty().map { it.id },
                performerIds = item.performers.orEmpty().map { it.id },
                galleryIds = (item.galleries ?: item.gallery_refs).orEmpty().map { it.id },
                studioId = item.studio?.id,
                isImage = source == "images",
            )
        } to count
    }

    // MARK: - Storage

    private fun modelKey(): String? {
        val config = ServerConfigManager.activeConfig ?: return null
        return AITagStatsMath.storageKey(config.serverAddress, config.port ?: config.serverProtocol.defaultPort)
    }

    /** `filesDir/AITagStats/<host_port>.json` (iOS: Application Support/AITagStats/<key>.json). */
    private fun modelFile(): File? {
        val key = modelKey() ?: return null
        return File(File(Prefs.appContext.filesDir, "AITagStats"), "$key.json")
    }
}
