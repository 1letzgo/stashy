package de.letzgo.stashy.data.tools

import de.letzgo.stashy.data.Tag
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln

class AITagCooccurrenceTest {

    private val a = Tag(id = "A", name = "Alpha")
    private val b = Tag(id = "B", name = "Beta")
    private val c = Tag(id = "C", name = "Gamma")

    /**
     * Scenes — 1: [A,B] P, G, S · 2: [A,B] P, S · 3: [A,C] P · 4: untagged · 5: [B,C] Q
     */
    private fun builder(): Pair<AITagStatsBuilder, Int> {
        val builder = AITagStatsBuilder()
        val items = listOf(
            AITagStatsItem(listOf("A", "B"), listOf("P"), listOf("G"), "S"),
            AITagStatsItem(listOf("A", "B"), listOf("P"), studioId = "S"),
            AITagStatsItem(listOf("A", "C"), listOf("P")),
            AITagStatsItem(emptyList(), listOf("P"), studioId = "S"),
            AITagStatsItem(listOf("B", "C"), listOf("Q")),
        )
        val counted = items.count { builder.absorb(it) != AITagAbsorbed.Skipped }
        return builder to counted
    }

    private fun model(tags: List<Tag> = listOf(a, b, c)): AITagStatsModel {
        val (builder, counted) = builder()
        return builder.build(tags, counted, builtAt = 0.0)
    }

    private fun sceneTarget(tags: List<Tag> = emptyList(), performers: List<String> = listOf("P"), studio: String? = null, galleries: List<String> = emptyList()) =
        AITagTarget(AITagTarget.Kind.Scene, "1", tags, performerIds = performers, studioId = studio, galleryIds = galleries)

    private fun imageTarget(tags: List<Tag> = emptyList(), performers: List<String> = emptyList(), galleries: List<String> = emptyList()) =
        AITagTarget(AITagTarget.Kind.Image, "1", tags, performerIds = performers, galleryIds = galleries)

    // A library of 1000 scenes: HD on most, MID on a third, OUT and BEACH rare and going together.
    private val hd = Tag(id = "HD", name = "HD")
    private val mid = Tag(id = "MID", name = "Mid")
    private val out = Tag(id = "OUT", name = "Outdoor")
    private val beach = Tag(id = "BEACH", name = "Beach")
    private val rare = Tag(id = "RARE", name = "Rare")

    private fun library(images: AITagKindStats = AITagKindStats(), galleryCounts: Map<String, Map<String, Int>> = emptyMap(), galleryTotals: Map<String, Int> = emptyMap()) = AITagStatsModel(
        version = AITagStatsMath.MODEL_VERSION, builtAt = 0.0, itemCount = 1000,
        tags = listOf(hd, mid, out, beach, rare),
        scenes = AITagKindStats(
            itemCount = 1000,
            performerCounts = mapOf(
                "P" to mapOf("HD" to 16, "OUT" to 6, "MID" to 6),
                "Q" to mapOf("HD" to 160),
                "R" to mapOf("RARE" to 1),
            ),
            performerTotals = mapOf("P" to 20, "Q" to 200, "R" to 1),
            pairCounts = mapOf("BEACH" to mapOf("OUT" to 30)),
            tagTotals = mapOf("HD" to 800, "MID" to 300, "OUT" to 50, "BEACH" to 40, "RARE" to 10),
        ),
        images = images, galleryCounts = galleryCounts, galleryTotals = galleryTotals,
    )

    private fun logit(p: Double) = ln(p / (1 - p))
    private fun sigmoid(x: Double) = 1 / (1 + exp(-x))
    private fun base(carried: Double, items: Double = 1000.0) = (carried + 0.5) / (items + 1)
    /** One scope's shift: its rate pulled toward the base rate, weighted by how far the count is from chance. */
    private fun shift(count: Double, total: Double, strength: Double, base: Double): Double {
        val rate = (count + strength * base) / (total + strength)
        return (logit(rate) - logit(base)) * (1 - exp(-abs(count - total * base) / AITagStatsMath.SURPRISE_SCALE))
    }
    private fun confidence(base: Double, vararg shifts: Double) = sigmoid(logit(base) + shifts.sum())

    // MARK: Counting

    @Test
    fun countsTagsPerScopeAndSkipsUntaggedItems() {
        val (builder, counted) = builder()
        assertEquals(4, counted)
        assertEquals(4, builder.scenes.itemCount)
        assertEquals(0, builder.images.itemCount)
        assertEquals(mapOf("A" to 3, "B" to 3, "C" to 2), builder.scenes.tagTotals.toMap())
        assertEquals(3, builder.scenes.performerTotals["P"])
        assertEquals(1, builder.scenes.performerTotals["Q"])
        assertEquals(mapOf("A" to 3, "B" to 2, "C" to 1), builder.scenes.performerCounts["P"]?.toMap())
        assertEquals(mapOf("A" to 1, "B" to 1), builder.galleryCounts["G"]?.toMap())
        assertEquals(2, builder.scenes.studioTotals["S"])
        assertEquals(mapOf("A" to 2, "B" to 2), builder.scenes.studioCounts["S"]?.toMap())
    }

    @Test
    fun countsCooccurrenceInBothDirections() {
        val (builder, _) = builder()
        assertEquals(mapOf("B" to 2, "C" to 1), builder.scenes.pairCounts["A"]?.toMap())
        assertEquals(mapOf("A" to 2, "C" to 1), builder.scenes.pairCounts["B"]?.toMap())
        assertEquals(mapOf("A" to 1, "B" to 1), builder.scenes.pairCounts["C"]?.toMap())
    }

    @Test
    fun scenesAndImagesAreCountedApart() {
        val builder = AITagStatsBuilder()
        builder.absorb(AITagStatsItem(listOf("A"), listOf("P")))
        builder.absorb(AITagStatsItem(listOf("B"), listOf("P"), isImage = true))
        assertEquals(mapOf("A" to 1), builder.scenes.performerCounts["P"]?.toMap())
        assertEquals(mapOf("B" to 1), builder.images.performerCounts["P"]?.toMap())
        assertEquals(mapOf("A" to 1), builder.scenes.tagTotals.toMap())
        assertEquals(mapOf("B" to 1), builder.images.tagTotals.toMap())
    }

    @Test
    fun aGalleryCountsWithItsFirstImagesOnly() {
        val builder = AITagStatsBuilder(galleryImageCap = 2)
        val image = AITagStatsItem(listOf("A", "B"), listOf("P"), listOf("G"), isImage = true)
        assertEquals(listOf(AITagAbsorbed.Counted, AITagAbsorbed.Counted, AITagAbsorbed.GalleryOnly), List(3) { builder.absorb(image) })
        // An image without a gallery and a scene of the gallery are not capped.
        assertEquals(AITagAbsorbed.Counted, builder.absorb(AITagStatsItem(listOf("A"), listOf("P"), isImage = true)))
        assertEquals(AITagAbsorbed.Counted, builder.absorb(AITagStatsItem(listOf("A"), listOf("P"), listOf("G"))))
        assertEquals(3, builder.images.itemCount)
        assertEquals(3, builder.images.performerTotals["P"])
        assertEquals(2, builder.images.pairCounts["A"]?.get("B"))
        // The gallery itself knows every item.
        assertEquals(4, builder.galleryTotals["G"])
        assertEquals(mapOf("A" to 4, "B" to 3), builder.galleryCounts["G"]?.toMap())
    }

    @Test
    fun trimKeepsAssociatedPartnersNotFrequentOnes() {
        // X is on 10 of 100 items. a: on half the library, met as often as chance says → out.
        // b and c: far more often than chance. d: seen together once → out.
        val pairs = mapOf("X" to mapOf("a" to 5, "b" to 5, "c" to 2, "d" to 1))
        val totals = mapOf("X" to 10, "a" to 50, "b" to 6, "c" to 2, "d" to 1)
        val trimmed = AITagStatsMath.trimPairs(pairs, totals, itemCount = 100)
        assertEquals(listOf("b", "c"), trimmed["X"]?.keys?.toList())
        assertEquals(mapOf("b" to 5), AITagStatsMath.trimPairs(pairs, totals, itemCount = 100, limit = 1)["X"])
        // Four scenes, A and B on three each and together on two: fewer than chance.
        assertTrue(model().scenes.pairCounts.isEmpty())
    }

    // MARK: Scoring

    @Test
    fun aScopeRateIsPulledTowardTheBaseRate() {
        val result = AITagStatsMath.suggest(model(), sceneTarget())
        // A: 3 of P's 3 scenes at a base rate of 3.5 / 5. B: 2 of 3, as often as everywhere, but likely.
        // C: 1 of 3 at a base rate of one half — neither likely nor above the usual → not shown.
        assertEquals(listOf("A", "B"), result.map { it.tag.id })
        assertEquals(confidence(0.7, shift(3.0, 3.0, 4.0, 0.7)), result[0].confidence, 1e-9)
        assertEquals(confidence(0.7, shift(2.0, 3.0, 4.0, 0.7)), result[1].confidence, 1e-9)
        assertTrue(result.all { it.source == AITagSuggestion.Source.Performer })
    }

    @Test
    fun aTagAtItsBaseRateIsOnlyShownWhenLikely() {
        val result = AITagStatsMath.suggest(library(), sceneTarget()).associateBy { it.tag.id }
        // HD: 80 % for P as everywhere — likely, so shown. MID: 30 % as everywhere — says nothing.
        assertEquals(base(800.0), result.getValue("HD").confidence, 1e-3)
        assertNull(result["MID"])
        // OUT: 5 % of the library, 30 % of P's scenes.
        val expected = confidence(base(50.0), shift(6.0, 20.0, 4.0, base(50.0)))
        assertEquals(expected, result.getValue("OUT").confidence, 1e-9)
        assertTrue(expected > 0.2)
        assertEquals(AITagSuggestion.Source.Performer, result.getValue("OUT").source)
    }

    @Test
    fun groupsThatAgreeAreDamped() {
        val result = AITagStatsMath.suggest(library(), sceneTarget(tags = listOf(beach))).first { it.tag.id == "OUT" }
        val p0 = base(50.0)
        val performer = shift(6.0, 20.0, 4.0, p0)
        val related = shift(30.0, 40.0, 4.0, p0)
        assertTrue(related > performer)
        assertEquals(confidence(p0, related, AITagStatsMath.FURTHER_GROUP * performer), result.confidence, 1e-9)
        assertEquals(AITagSuggestion.Source.Related, result.source)
        // The item's own tag says more than its performer alone.
        assertTrue(result.confidence > AITagStatsMath.suggest(library(), sceneTarget()).first { it.tag.id == "OUT" }.confidence)
    }

    @Test
    fun aPerformerWhoNeverHasTheTagHoldsItBackButCannotRuleItOut() {
        val withP = AITagStatsMath.suggest(library(), sceneTarget(tags = listOf(beach))).first { it.tag.id == "OUT" }
        val withQ = AITagStatsMath.suggest(library(), sceneTarget(tags = listOf(beach), performers = listOf("Q"))).first { it.tag.id == "OUT" }
        val p0 = base(50.0)
        assertTrue(shift(0.0, 200.0, 4.0, p0) < AITagStatsMath.MIN_GROUP_SHIFT)
        assertEquals(confidence(p0, shift(30.0, 40.0, 4.0, p0), AITagStatsMath.MIN_GROUP_SHIFT), withQ.confidence, 1e-9)
        assertTrue(withQ.confidence < withP.confidence)
        assertEquals(AITagSuggestion.Source.Related, withQ.source)
    }

    @Test
    fun oneSupportingPerformerIsEnough() {
        val alone = AITagStatsMath.suggest(library(), sceneTarget()).first { it.tag.id == "OUT" }
        val together = AITagStatsMath.suggest(library(), sceneTarget(performers = listOf("Q", "P"))).first { it.tag.id == "OUT" }
        assertEquals(alone.confidence, together.confidence, 1e-9)
    }

    @Test
    fun oneOfOneIsNotACertainty() {
        val result = AITagStatsMath.suggest(library(), sceneTarget(performers = listOf("R"))).single()
        assertEquals("RARE", result.tag.id)
        assertEquals(confidence(base(10.0), shift(1.0, 1.0, 4.0, base(10.0))), result.confidence, 1e-9)
        assertTrue(result.confidence < 0.25)
    }

    @Test
    fun theOtherKindCountsALittle() {
        // No images counted: an image is scored on a quarter of the scene counts.
        val result = AITagStatsMath.suggest(library(), imageTarget(performers = listOf("P"))).associateBy { it.tag.id }
        val p0 = (0.25 * 50 + 0.5) / (250 + 1)
        assertEquals(confidence(p0, shift(1.5, 5.0, 4.0, p0)), result.getValue("OUT").confidence, 1e-9)
        // With images of its own the image counts lead.
        val images = AITagKindStats(itemCount = 100, performerCounts = mapOf("P" to mapOf("RARE" to 9)), performerTotals = mapOf("P" to 10), tagTotals = mapOf("RARE" to 10))
        val own = AITagStatsMath.suggest(library(images = images), imageTarget(performers = listOf("P"))).first()
        assertEquals("RARE", own.tag.id)
    }

    @Test
    fun theGalleryIsItsOwnSignal() {
        val images = AITagKindStats(itemCount = 100, tagTotals = mapOf("BEACH" to 20))
        val m = library(images = images, galleryCounts = mapOf("G" to mapOf("BEACH" to 30)), galleryTotals = mapOf("G" to 40))
        val result = AITagStatsMath.suggest(m, imageTarget(galleries = listOf("G"))).single()
        val p0 = (20 + 0.25 * 40 + 0.5) / (100 + 250 + 1)
        assertEquals("BEACH", result.tag.id)
        assertEquals(confidence(p0, shift(30.0, 40.0, 2.0, p0)), result.confidence, 1e-9)
        assertEquals(AITagSuggestion.Source.Gallery, result.source)
    }

    // MARK: What the item says about itself

    @Test
    fun tagsThatNeverMeetRuleEachOtherOut() {
        // 1000 items: X on 200, Y on 100 — chance alone would put them together on 20.
        val totals = mapOf("X" to 200, "Y" to 100, "Z" to 90, "small" to 20)
        val pairs = mapOf("X" to mapOf("Y" to 1, "Z" to 18), "Y" to mapOf("X" to 1), "Z" to mapOf("X" to 18))
        val excludes = AITagStatsMath.exclusions(pairs, totals, itemCount = 1000)
        assertEquals(listOf("Y"), excludes["X"])        // Z meets X as chance says; "small" is too rare to tell
        assertEquals(listOf("X"), excludes["Y"])        // Y and Z: 9 expected, too few to tell
        assertNull(excludes["Z"])
        assertNull(excludes["small"])
        // With Y on 120 chance expects Y and Z together on 10.8: never seen, so they rule each other out.
        val more = AITagStatsMath.exclusions(pairs, totals + ("Y" to 120), itemCount = 1000)
        assertEquals(listOf("X", "Z"), more["Y"])
        assertEquals(listOf("Y"), more["Z"])
    }

    @Test
    fun anExcludedTagIsHeldBack() {
        val m = library().let { it.copy(scenes = it.scenes.copy(excludes = mapOf("MID" to listOf("OUT")))) }
        val free = AITagStatsMath.suggest(m, sceneTarget()).first { it.tag.id == "OUT" }
        val p0 = base(50.0)
        // The scene carries MID, which rules OUT out: it stays possible, far down.
        val held = AITagStatsMath.suggest(m, sceneTarget(tags = listOf(mid))).firstOrNull { it.tag.id == "OUT" }
        val expected = confidence(p0, shift(6.0, 20.0, 4.0, p0), AITagStatsMath.EXCLUDED_SHIFT)
        assertTrue(expected < free.confidence / 5)
        if (expected >= AITagStatsMath.MIN_CONFIDENCE && expected >= p0 * AITagStatsMath.MIN_LIFT) assertEquals(expected, held!!.confidence, 1e-9) else assertNull(held)
    }

    @Test
    fun aTagNamedInTheTitleIsSuggested() {
        val phrases = AITagStatsMath.phraseIndex(listOf(hd, out, beach, Tag(id = "x", name = "X")), mapOf("BEACH" to listOf("Sea-Side", "Outdoor")))
        // "Outdoor" is the name of one tag and an alias of another: it belongs to neither.
        assertEquals(mapOf("hd" to "HD", "beach" to "BEACH", "sea side" to "BEACH"), phrases)
        assertEquals(setOf("BEACH"), AITagStatsMath.titleMatches("A day at the SEA SIDE (hdr)", phrases))
        assertEquals(setOf("HD", "BEACH"), AITagStatsMath.titleMatches("beach.party_HD.mp4", phrases))
        assertTrue(AITagStatsMath.titleMatches(null, phrases).isEmpty())

        val m = library().copy(aliases = mapOf("BEACH" to listOf("Sea-Side")))
        val target = sceneTarget(performers = emptyList()).copy(title = "A day at the sea side")
        val result = AITagStatsMath.suggest(m, target).single()
        assertEquals("BEACH", result.tag.id)
        assertEquals(confidence(base(40.0), AITagStatsMath.TITLE_SHIFT), result.confidence, 1e-9)
        assertEquals(AITagSuggestion.Source.Title, result.source)
    }

    @Test
    fun aTagOfTheScenesMarkersIsSuggested() {
        val target = sceneTarget(performers = emptyList()).copy(markerTagIds = listOf("RARE", "HD"))
        val result = AITagStatsMath.suggest(library(), target).associateBy { it.tag.id }
        assertEquals(confidence(base(10.0), AITagStatsMath.MARKER_SHIFT), result.getValue("RARE").confidence, 1e-9)
        assertEquals(AITagSuggestion.Source.Marker, result.getValue("RARE").source)
        assertTrue(result.containsKey("HD"))
        // Markers themselves and images take nothing from it.
        assertTrue(AITagStatsMath.suggest(library(), imageTarget().copy(markerTagIds = listOf("RARE"))).isEmpty())
    }

    @Test
    fun theClosestScenesVote() {
        val scenes = listOf(
            AITagNeighbor("1", listOf("HD"), listOf("P"), null, "2026-01-01"),           // the scene itself
            AITagNeighbor("2", listOf("HD", "RARE"), listOf("P"), "S", "2026-01-01"),    // same shoot
            AITagNeighbor("3", listOf("HD", "RARE"), listOf("P"), null, null),           // same performer
            AITagNeighbor("4", listOf("MID"), listOf("Q"), "S", null),                   // only the studio: not close enough
            AITagNeighbor("5", emptyList(), listOf("P"), null, null),                    // untagged: says nothing
        )
        val target = sceneTarget(tags = listOf(hd), studio = "S").copy(date = "2026-01-01")
        val (counts, total) = AITagStatsMath.neighborVotes(scenes, target, library().scenes.tagTotals, 1000)!!
        // 2: performer 2 + studio 1 + shared HD + same day 2. 3: performer 2 + shared HD.
        val hdRarity = 1.5 * maxOf(0.15, ln(1000.0 / 800) / ln(1000.0))
        val near = 5 + hdRarity
        val far = 2 + hdRarity
        assertEquals(1 + far / near, total, 1e-9)
        assertEquals(total, counts.getValue("RARE"), 1e-9)
        assertNull(counts["MID"])
        assertNull(AITagStatsMath.neighborVotes(scenes, imageTarget(performers = listOf("P")), emptyMap(), 1000))

        val result = AITagStatsMath.suggest(library(), target.copy(performerIds = emptyList()), neighbors = scenes).first()
        assertEquals("RARE", result.tag.id)
        assertEquals(AITagSuggestion.Source.Similar, result.source)
    }

    @Test
    fun existingDismissedAndUnknownTagsAreDropped() {
        assertEquals(listOf("HD"), AITagStatsMath.suggest(library(), sceneTarget(tags = listOf(out))).map { it.tag.id })
        assertEquals(listOf("HD"), AITagStatsMath.suggest(library(), sceneTarget(), dismissals = mapOf("OUT" to 1)).map { it.tag.id })
        val noOut = library().copy(tags = listOf(hd, mid))
        assertEquals(listOf("HD"), AITagStatsMath.suggest(noOut, sceneTarget()).map { it.tag.id })
    }

    @Test
    fun maxSuggestionsCapsTheListAndNothingToSayGivesNone() {
        assertEquals(listOf("HD"), AITagStatsMath.suggest(library(), sceneTarget(), maxSuggestions = 1).map { it.tag.id })
        assertEquals(1, AITagStatsMath.suggest(library(), sceneTarget(), maxSuggestions = 0).size)
        assertEquals(2, AITagStatsMath.suggest(library(), sceneTarget(), maxSuggestions = 8).size)
        assertTrue(AITagStatsMath.suggest(library(), sceneTarget(performers = listOf("unknown"))).isEmpty())
    }

    @Test
    fun relatedTagWeightsAreShareOfTheSourceTagOnScenes() {
        val weights = AITagStatsMath.relatedTagWeights(library(), listOf("BEACH"))
        assertEquals(mapOf("OUT" to 30 / 40.0), weights)
        assertTrue(AITagStatsMath.relatedTagWeights(null, listOf("BEACH")).isEmpty())
        // Partners that are themselves source tags are skipped.
        assertTrue(AITagStatsMath.relatedTagWeights(library(), listOf("BEACH", "OUT")).isEmpty())
    }

    @Test
    fun performerTagCountsAddScenesAndImages() {
        val images = AITagKindStats(itemCount = 10, performerCounts = mapOf("P" to mapOf("OUT" to 4)), performerTotals = mapOf("P" to 10))
        val counts = AITagStatsMath.performerTagCounts(library(images = images), sceneTarget(performers = listOf("P", "Q")))
        assertEquals(10, counts["OUT"])
        assertEquals(160, counts["HD"])
    }

    // MARK: Local updates

    @Test
    fun addingATagUpdatesCountsAndPairs() {
        val m = model(tags = listOf(a, b))
        val updated = AITagStatsMath.applyLocalUpdate(m, sceneTarget(tags = listOf(a)), listOf(a, c))!!
        assertEquals(2, updated.scenes.performerCounts["P"]?.get("C"))
        assertEquals(3, updated.scenes.performerTotals["P"])          // was counted, still counted
        assertEquals(m.itemCount, updated.itemCount)
        assertEquals(m.scenes.itemCount, updated.scenes.itemCount)
        assertEquals(3, updated.scenes.tagTotals["C"])
        assertEquals(1, updated.scenes.pairCounts["A"]?.get("C"))
        assertEquals(1, updated.scenes.pairCounts["C"]?.get("A"))
        assertEquals(m.images, updated.images)
        assertTrue(updated.tags.any { it.id == "C" })           // vocabulary grows
    }

    @Test
    fun firstTagMakesTheItemCount() {
        val m = model()
        val updated = AITagStatsMath.applyLocalUpdate(m, sceneTarget(), listOf(a))!!
        assertEquals(4, updated.scenes.performerTotals["P"])
        assertEquals(m.itemCount + 1, updated.itemCount)
        assertEquals(m.scenes.itemCount + 1, updated.scenes.itemCount)
    }

    @Test
    fun removingTagsTakesTheirPairsAlong() {
        val m = library().let { it.copy(scenes = it.scenes.copy(pairCounts = mapOf("OUT" to mapOf("BEACH" to 30, "HD" to 3), "BEACH" to mapOf("OUT" to 30)))) }
        val updated = AITagStatsMath.applyLocalUpdate(m, sceneTarget(tags = listOf(out, beach, hd)), listOf(hd))!!
        assertEquals(mapOf("BEACH" to 29, "HD" to 2), updated.scenes.pairCounts["OUT"])
        assertEquals(mapOf("OUT" to 29), updated.scenes.pairCounts["BEACH"])
        assertEquals(49, updated.scenes.tagTotals["OUT"])
        assertEquals(1000, updated.scenes.itemCount)
    }

    @Test
    fun noChangeReturnsNullAndMarkersOnlyTouchTheVocabulary() {
        val m = model(tags = listOf(a, b))
        assertNull(AITagStatsMath.applyLocalUpdate(m, sceneTarget(tags = listOf(a)), listOf(a)))
        val marker = AITagTarget(AITagTarget.Kind.Marker, "m1", listOf(a), primaryTagId = "A", performerIds = listOf("P"))
        val updated = AITagStatsMath.applyLocalUpdate(m, marker, listOf(a, c))!!
        assertEquals(m.scenes, updated.scenes)
        assertEquals(m.images, updated.images)
        assertTrue(updated.tags.any { it.id == "C" })
    }

    @Test
    fun anImageOfALargeGalleryOnlyChangesTheGallery() {
        val images = AITagKindStats(itemCount = 25, performerCounts = mapOf("P" to mapOf("HD" to 25)), performerTotals = mapOf("P" to 25), tagTotals = mapOf("HD" to 25))
        val m = library(images = images, galleryCounts = mapOf("G" to mapOf("HD" to 60)), galleryTotals = mapOf("G" to 60))
        val target = imageTarget(tags = listOf(hd), performers = listOf("P"), galleries = listOf("G"))
        val updated = AITagStatsMath.applyLocalUpdate(m, target, listOf(hd, out))!!
        assertEquals(1, updated.galleryCounts["G"]?.get("OUT"))
        assertEquals(m.images, updated.images)
        // The build knows better: this image was one of the counted ones.
        val counted = AITagStatsMath.applyLocalUpdate(m, target, listOf(hd, out), countsInKind = true)!!
        assertEquals(1, counted.images.performerCounts["P"]?.get("OUT"))
        assertEquals(1, counted.images.tagTotals["OUT"])
    }

    @Test
    fun bulkApplyFillsThePerformerInBothKinds() {
        val images = AITagKindStats(itemCount = 30, performerCounts = mapOf("P" to mapOf("HD" to 5)), performerTotals = mapOf("P" to 12))
        val plan = AITagBulkPlan(AITagBulkScope.Performer, rare, imageIds = List(12) { "i$it" }, sceneIds = List(20) { "s$it" })
        val updated = AITagStatsMath.applyBulk(library(images = images), plan, sceneTarget())
        assertEquals(20, updated.scenes.performerCounts["P"]?.get("RARE"))
        assertEquals(12, updated.images.performerCounts["P"]?.get("RARE"))
        assertEquals(20, updated.scenes.tagTotals["RARE"])
        assertEquals(12, updated.images.tagTotals["RARE"])
    }

    // MARK: Persistence

    @Test
    fun statsFileRoundTrips() {
        val m = model().copy(builtAt = 812_345_678.5)
        val text = AITagStatsMath.encode(m)
        for (key in listOf("version", "builtAt", "itemCount", "tags", "scenes", "images", "performerCounts", "performerTotals",
            "galleryCounts", "galleryTotals", "studioCounts", "studioTotals", "pairCounts", "tagTotals", "excludes", "aliases")) {
            assertTrue("missing $key", text.contains("\"$key\""))
        }
        assertEquals(m, AITagStatsMath.decode(text))
    }

    @Test
    fun decodesAnIosShapedFile() {
        val ios = """
            {"version":6,"builtAt":0,"itemCount":1,"aliases":{"1":["Flora"]},
             "tags":[{"id":"1","name":"Plants","scene_count":1}],
             "scenes":{"itemCount":1,"performerCounts":{"7":{"1":1}},"performerTotals":{"7":1},
                       "studioCounts":{"3":{"1":1}},"studioTotals":{"3":1},"pairCounts":{},"tagTotals":{"1":1},"excludes":{"1":["2"]}},
             "images":{"itemCount":0,"performerCounts":{},"performerTotals":{},
                       "studioCounts":{},"studioTotals":{},"pairCounts":{},"tagTotals":{},"excludes":{}},
             "galleryCounts":{},"galleryTotals":{}}
        """.trimIndent()
        val m = AITagStatsMath.decode(ios)!!
        assertEquals(AITagStatsMath.MODEL_VERSION, m.version)
        assertEquals("Plants", m.tags.single().name)
        assertEquals(1, m.tags.single().sceneCount)
        assertEquals(1, m.scenes.performerCounts["7"]?.get("1"))
        assertEquals(listOf("2"), m.scenes.excludes["1"])
        assertEquals(listOf("Flora"), m.aliases["1"])
        assertEquals(978_307_200_000L, m.builtAtMillis)
        assertNull(AITagStatsMath.decode("not json"))
    }

    @Test
    fun dismissalsRoundTrip() {
        val map = mapOf("A" to 1, "B" to 3)
        assertEquals(map, AITagStatsMath.decodeDismissals(AITagStatsMath.encodeDismissals(map)))
        assertTrue(AITagStatsMath.decodeDismissals(null).isEmpty())
    }

    @Test
    fun storageKeyMirrorsIos() {
        assertEquals("stash_local_9999", AITagStatsMath.storageKey(" Stash.Local ", "9999"))
        assertEquals("192_168_1_5_443", AITagStatsMath.storageKey("192.168.1.5", "443"))
        assertNull(AITagStatsMath.storageKey("  ", "443"))
        assertFalse(AITagStatsMath.storageKey("a-b", "1")!!.contains("-"))
    }
}
