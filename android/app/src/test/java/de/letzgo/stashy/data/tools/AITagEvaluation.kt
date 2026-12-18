package de.letzgo.stashy.data.tools

import de.letzgo.stashy.data.Tag

/**
 * Measures tag suggestions on a tagged library: one tag of an item is hidden, the item is taken
 * out of the statistics, and the scorer is asked for its list. A hit is the hidden tag in it.
 * Without this number every change to the scoring is a matter of taste.
 */
object AITagEvaluation {
    data class Item(
        val id: String,
        val stats: AITagStatsItem,
        val title: String? = null,
        /** Scenes: the tags of the scene's markers. */
        val markerTagIds: List<String> = emptyList(),
        val date: String? = null,
    )

    data class Result(
        val name: String,
        val cases: Int,
        /** Share of cases with the hidden tag first, in the first 5 and in the first 8. */
        val hit1: Double,
        val hit5: Double,
        val hit8: Double,
        /** Mean of 1 / position of the hidden tag (0 when it is not in the list). */
        val mrr: Double,
        /** Tags shown per item on average. */
        val listSize: Double,
        /** Share of the shown tags, hidden one aside, that most of the library carries (base rate over 50 %). */
        val commonShare: Double,
    ) {
        fun row(): String = "| %s | %d | %.1f %% | %.1f %% | %.1f %% | %.3f | %.1f | %.1f %% |"
            .format(java.util.Locale.ROOT, name, cases, hit1 * 100, hit5 * 100, hit8 * 100, mrr, listSize, commonShare * 100)

        companion object {
            const val HEADER = "| Scorer | Cases | Hit@1 | Hit@5 | Hit@8 | MRR | Shown | Common |\n|---|---|---|---|---|---|---|---|"
        }
    }

    /** A scorer under test: its statistics and its ranked tag ids for a target. */
    class Scorer(
        val name: String,
        val builder: () -> AITagStatsBuilder,
        val freeze: (AITagStatsBuilder, List<Tag>, Int, Map<String, List<String>>) -> AITagStatsModel,
        /** The statistics, the item, and the library's scenes for the neighbour signal. */
        val rank: (AITagStatsModel, AITagTarget, List<AITagNeighbor>) -> List<String>,
    )

    val current = Scorer(
        name = "new",
        builder = { AITagStatsBuilder() },
        freeze = { b, tags, count, aliases -> b.build(tags, count, builtAt = 0.0, aliases = aliases) },
        rank = { model, target, neighbors -> AITagStatsMath.suggest(model, target, maxSuggestions = 8, neighbors = neighbors).map { it.tag.id } },
    )

    /** The new scoring on the statistics alone: no title, no markers, no neighbour scenes. */
    val statisticsOnly = Scorer(
        name = "new, statistics only",
        builder = { AITagStatsBuilder() },
        freeze = { b, tags, count, _ -> b.build(tags, count, builtAt = 0.0) },
        rank = { model, target, _ ->
            AITagStatsMath.suggest(model, target.copy(title = null, markerTagIds = emptyList()), maxSuggestions = 8).map { it.tag.id }
        },
    )

    /** The scoring before model 5, on its own counting: no gallery cap, partners by frequency. */
    val legacy = Scorer(
        name = "old",
        builder = { AITagStatsBuilder(galleryImageCap = Int.MAX_VALUE) },
        freeze = { b, tags, count, _ -> b.build(tags, count, builtAt = 0.0, trim = { pairs, _, _, limit -> LegacyTagScoring.trimPairs(pairs, limit) }) },
        rank = { model, target, _ -> LegacyTagScoring.suggest(model, target, maxSuggestions = 8) },
    )

    /**
     * Leave-one-out over at most [maxCases] items (evenly spread, same ones for every scorer).
     * [onlyImages]: null = every item, otherwise only that kind is asked; the statistics always
     * hold the whole library.
     */
    fun run(
        items: List<Item>,
        tags: List<Tag>,
        scorer: Scorer,
        maxCases: Int = 2000,
        onlyImages: Boolean? = null,
        aliases: Map<String, List<String>> = emptyMap(),
        /** Every case: the hidden tag and its position in the list (-1 = not in it). */
        onCase: ((hidden: Tag, position: Int) -> Unit)? = null,
    ): Result {
        val builder = scorer.builder()
        val absorbed = HashMap<String, AITagAbsorbed>()
        var counted = 0
        for (item in items) {
            val result = builder.absorb(item.stats)
            absorbed[item.id] = result
            if (result != AITagAbsorbed.Skipped) counted += 1
        }
        val model = scorer.freeze(builder, tags, counted, aliases)
        val neighbors = items.filter { !it.stats.isImage }.map { AITagNeighbor(it.id, it.stats.tagIds, it.stats.performerIds, it.stats.studioId, it.date) }
        val tagsById = tags.associateBy { it.id }
        val totalItems = (model.scenes.itemCount + model.images.itemCount).coerceAtLeast(1)

        val asked = items.filter { it.stats.tagIds.isNotEmpty() && (onlyImages == null || it.stats.isImage == onlyImages) }
        val stride = maxOf(1, (asked.size + maxCases - 1) / maxCases)
        var cases = 0
        var hit1 = 0
        var hit5 = 0
        var hit8 = 0
        var reciprocal = 0.0
        var shown = 0
        var common = 0
        var others = 0
        for ((position, item) in asked.withIndex()) {
            if (position % stride != 0) continue
            val all = item.stats.tagIds.distinct().sorted().mapNotNull { tagsById[it] }
            if (all.isEmpty()) continue
            val hidden = all[Math.floorMod(item.id.hashCode(), all.size)]
            val kind = if (item.stats.isImage) AITagTarget.Kind.Image else AITagTarget.Kind.Scene
            val full = AITagTarget(
                kind, item.id, all, performerIds = item.stats.performerIds, studioId = item.stats.studioId, galleryIds = item.stats.galleryIds,
                title = item.title, markerTagIds = item.markerTagIds, date = item.date,
            )
            // The statistics without this item, then the item with one tag missing.
            val without = AITagStatsMath.applyLocalUpdate(model, full, emptyList(), countsInKind = absorbed[item.id] == AITagAbsorbed.Counted) ?: model
            val ranked = scorer.rank(without, full.copy(tags = all - hidden), neighbors).take(8)
            cases += 1
            shown += ranked.size
            for (id in ranked) {
                if (id == hidden.id) continue
                others += 1
                val carried = (model.scenes.tagTotals[id] ?: 0) + (model.images.tagTotals[id] ?: 0)
                if (carried * 2 > totalItems) common += 1
            }
            val index = ranked.indexOf(hidden.id)
            onCase?.invoke(hidden, index)
            if (index < 0) continue
            if (index == 0) hit1 += 1
            if (index < 5) hit5 += 1
            hit8 += 1
            reciprocal += 1.0 / (index + 1)
        }
        val n = maxOf(1, cases).toDouble()
        return Result(scorer.name, cases, hit1 / n, hit5 / n, hit8 / n, reciprocal / n, shown / n, if (others > 0) common.toDouble() / others else 0.0)
    }
}

/**
 * The scoring that shipped before model 5, kept as the baseline of the measurement: the tag's
 * share in each scope (scenes and images in one count), the strongest signal plus 15 % of the
 * weaker one, the best 8 without a threshold.
 */
object LegacyTagScoring {
    fun trimPairs(pairs: Map<String, Map<String, Int>>, limit: Int): Map<String, Map<String, Int>> {
        val out = LinkedHashMap<String, Map<String, Int>>()
        for ((tagId, partners) in pairs) {
            val kept = partners.entries
                .filter { it.value >= 2 }
                .sortedWith(compareByDescending<Map.Entry<String, Int>> { it.value }.thenBy { it.key })
                .take(limit)
            if (kept.isNotEmpty()) out[tagId] = kept.associate { it.key to it.value }
        }
        return out
    }

    private fun combine(lhs: Double, rhs: Double): Double = minOf(1.0, maxOf(lhs, rhs) + 0.15 * minOf(lhs, rhs))

    private fun merged(a: Map<String, Int>?, b: Map<String, Int>?): Map<String, Int> {
        val out = HashMap<String, Int>(a.orEmpty())
        b?.forEach { (key, value) -> out[key] = (out[key] ?: 0) + value }
        return out
    }

    fun suggest(model: AITagStatsModel, target: AITagTarget, maxSuggestions: Int = 8): List<String> {
        val existing = target.tags.map { it.id }.toSet()
        val known = model.tags.map { it.id }.toSet()
        val scores = LinkedHashMap<String, Double>()

        fun absorb(counts: Map<String, Int>, total: Int, weight: Double) {
            if (total <= 0) return
            for ((tagId, count) in counts) {
                if (tagId in existing || tagId !in known) continue
                val score = weight * count / (total + 1.0)
                scores[tagId] = scores[tagId]?.let { combine(it, score) } ?: score
            }
        }

        val s = model.scenes
        val i = model.images
        for (p in target.performerIds) absorb(merged(s.performerCounts[p], i.performerCounts[p]), (s.performerTotals[p] ?: 0) + (i.performerTotals[p] ?: 0), 1.0)
        for (g in target.galleryIds) absorb(model.galleryCounts[g].orEmpty(), model.galleryTotals[g] ?: 0, 0.95)
        target.studioId?.let { st -> absorb(merged(s.studioCounts[st], i.studioCounts[st]), (s.studioTotals[st] ?: 0) + (i.studioTotals[st] ?: 0), 0.8) }
        for (tag in target.tags) absorb(merged(s.pairCounts[tag.id], i.pairCounts[tag.id]), (s.tagTotals[tag.id] ?: 0) + (i.tagTotals[tag.id] ?: 0), 1.0)

        return scores.entries
            .sortedWith(compareByDescending<Map.Entry<String, Double>> { minOf(1.0, it.value) }.thenBy { it.key })
            .take(maxOf(1, maxSuggestions))
            .map { it.key }
    }
}
