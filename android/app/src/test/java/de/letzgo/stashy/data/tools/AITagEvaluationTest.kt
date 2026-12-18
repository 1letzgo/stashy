package de.letzgo.stashy.data.tools

import de.letzgo.stashy.data.Tag
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import kotlinx.serialization.json.put
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import kotlin.random.Random

class AITagEvaluationTest {

    /**
     * A made-up library with the traits the scoring has to cope with: a tag on most items, tags
     * that belong to a performer, tags that come in pairs across performers, and rare noise.
     */
    private fun library(seed: Int = 7, scenes: Int = 1500): Pair<List<AITagEvaluation.Item>, List<Tag>> {
        val random = Random(seed)
        val tags = ArrayList<Tag>()
        fun tag(name: String) = Tag(id = (tags.size + 1).toString(), name = name).also { tags += it }
        val common = tag("HD")
        val traits = (1..40).map { tag("Trait $it") }
        val themes = (1..12).map { tag("Theme $it") to tag("Detail $it") }
        val noise = (1..60).map { tag("Noise $it") }
        val sets = (1..30).map { tag("Set $it") }
        val performers = (1..80).map { index -> "p$index" to List(2) { traits[random.nextInt(traits.size)] } }
        // A performer's scenes come from five shoots, each on its own day and with its own set.
        val shoots = performers.associate { (id, _) -> id to List(5) { day -> "2026-01-%02d".format(day + 1) to sets[random.nextInt(sets.size)] } }

        val items = (1..scenes).map { index ->
            val (performer, own) = performers[random.nextInt(performers.size)]
            val ids = LinkedHashSet<String>()
            if (random.nextDouble() < 0.85) ids += common.id
            for (trait in own) if (random.nextDouble() < 0.8) ids += trait.id
            val (theme, detail) = themes[random.nextInt(themes.size)]
            if (random.nextDouble() < 0.7) {
                ids += theme.id
                if (random.nextDouble() < 0.75) ids += detail.id
            }
            if (random.nextDouble() < 0.3) ids += noise[random.nextInt(noise.size)].id
            val (date, set) = shoots.getValue(performer)[random.nextInt(5)]
            if (random.nextDouble() < 0.85) ids += set.id
            AITagEvaluation.Item("s$index", AITagStatsItem(ids.toList(), listOf(performer), studioId = "st${index % 6}"), date = date)
        }
        return items to tags
    }

    @Test
    fun measurementIsRepeatable() {
        val (items, tags) = library()
        val first = AITagEvaluation.run(items, tags, AITagEvaluation.current, maxCases = 300)
        val second = AITagEvaluation.run(items, tags, AITagEvaluation.current, maxCases = 300)
        assertEquals(first, second)
        assertTrue(first.cases in 250..300)
    }

    @Test
    fun theItemItselfIsOutOfItsOwnStatistics() {
        // One scene, one performer: with the scene taken out nothing is left to suggest from.
        val tags = listOf(Tag(id = "1", name = "A"), Tag(id = "2", name = "B"))
        val items = listOf(AITagEvaluation.Item("s1", AITagStatsItem(listOf("1", "2"), listOf("p"))))
        for (scorer in listOf(AITagEvaluation.current, AITagEvaluation.legacy)) {
            val result = AITagEvaluation.run(items, tags, scorer)
            assertEquals(1, result.cases)
            assertEquals(0.0, result.hit8, 0.0)
            assertEquals(0.0, result.listSize, 0.0)
        }
    }

    /**
     * A guard, not a verdict: on this clean made-up library both scorings find about the same,
     * so the new one must not fall behind. Which one is better is measured on a real library
     * ([realLibrary]).
     */
    @Test
    fun newScoringDoesNotFallBehindOnACleanLibrary() {
        val (items, tags) = library()
        val old = AITagEvaluation.run(items, tags, AITagEvaluation.legacy, maxCases = 600)
        val new = AITagEvaluation.run(items, tags, AITagEvaluation.statisticsOnly, maxCases = 600)
        println(AITagEvaluation.Result.HEADER)
        println(old.row())
        println(new.row())
        assertTrue("hit@8 ${new.hit8} < ${old.hit8}", new.hit8 >= old.hit8 - 0.01)
        assertTrue("mrr ${new.mrr} < ${old.mrr}", new.mrr >= old.mrr - 0.01)
        assertTrue("shown ${new.listSize} > ${old.listSize}", new.listSize <= old.listSize)
    }

    /** The scenes of one shoot share tags the performer's statistics hardly show: the neighbours do. */
    @Test
    fun neighbourScenesFindWhatTheStatisticsMiss() {
        val (items, tags) = library()
        val statistics = AITagEvaluation.run(items, tags, AITagEvaluation.statisticsOnly, maxCases = 600)
        val full = AITagEvaluation.run(items, tags, AITagEvaluation.current, maxCases = 600)
        println(statistics.row())
        println(full.row())
        assertTrue("hit@8 ${full.hit8} <= ${statistics.hit8}", full.hit8 > statistics.hit8)
        assertTrue("mrr ${full.mrr} <= ${statistics.mrr}", full.mrr > statistics.mrr)
    }

    // MARK: - A real library

    /**
     * Old against new on a real library. Runs only with a server:
     *
     *     STASHY_EVAL_SERVER=https://stash.example ./gradlew testSideloadDebugUnitTest \
     *         --tests 'de.letzgo.stashy.data.tools.AITagEvaluationTest.realLibrary'
     *
     * Optional: `STASHY_EVAL_API_KEY`, `STASHY_EVAL_CASES` (default 2000 per kind) and
     * `STASHY_EVAL_REPORT` (where the table goes; default the temp folder). Read-only: it asks for
     * ids of tagged scenes and images and the tag names, nothing is written to the server.
     */
    @Test
    fun realLibrary() {
        val server = System.getenv("STASHY_EVAL_SERVER")?.trim()?.trimEnd('/').orEmpty()
        assumeTrue("STASHY_EVAL_SERVER is not set", server.isNotEmpty())
        val apiKey = System.getenv("STASHY_EVAL_API_KEY").orEmpty()
        val maxCases = System.getenv("STASHY_EVAL_CASES")?.toIntOrNull() ?: 2000

        val tagRows = graphQL(server, apiKey, "{ findTags(filter: { per_page: -1 }) { tags { id name aliases } } }", buildJsonObject { })
            .path("findTags", "tags").jsonArray
        val tags = tagRows.map { Tag(id = it.jsonObject.text("id"), name = it.jsonObject.text("name")) }
        val aliases = tagRows.associate { row ->
            row.jsonObject.text("id") to (row.jsonObject["aliases"] as? JsonArray).orEmpty().mapNotNull { (it as? JsonPrimitive)?.content }
        }.filterValues { it.isNotEmpty() }
        val items = fetchItems(server, apiKey, images = false) + fetchItems(server, apiKey, images = true)
        val sceneCount = items.count { !it.stats.isImage }
        val imageCount = items.size - sceneCount

        val report = StringBuilder()
        report.appendLine("Tag suggestions, leave-one-out: ${tags.size} tags, $sceneCount tagged scenes, $imageCount tagged images")
        for ((title, onlyImages, present) in listOf(Triple("Scenes", false, sceneCount > 0), Triple("Images", true, imageCount > 0))) {
            if (!present) continue
            report.appendLine().appendLine("### $title").appendLine(AITagEvaluation.Result.HEADER)
            for (scorer in listOf(AITagEvaluation.legacy, AITagEvaluation.statisticsOnly, AITagEvaluation.current)) {
                report.appendLine(AITagEvaluation.run(items, tags, scorer, maxCases, onlyImages, aliases).row())
            }
        }
        println(report)
        val file = File(System.getenv("STASHY_EVAL_REPORT") ?: (System.getProperty("java.io.tmpdir") + "/stashy-tag-eval.md"))
        file.writeText(report.toString())
        println("Report: ${file.absolutePath}")
    }

    private fun fetchItems(server: String, apiKey: String, images: Boolean): List<AITagEvaluation.Item> {
        val field = if (images) "findImages" else "findScenes"
        val list = if (images) "images" else "scenes"
        val filterName = if (images) "image_filter" else "scene_filter"
        val filterType = if (images) "ImageFilterType" else "SceneFilterType"
        val extra = if (images) "title" else "title date scene_markers { primary_tag { id } tags { id } }"
        val query = "query(\$filter: FindFilterType, \$f: $filterType) { $field(filter: \$filter, $filterName: \$f) { $list { id $extra tags { id } performers { id } studio { id } galleries { id } } } }"
        val out = ArrayList<AITagEvaluation.Item>()
        var page = 1
        while (true) {
            val variables = buildJsonObject {
                put("filter", buildJsonObject { put("page", page); put("per_page", 500); put("sort", "id"); put("direction", "ASC") })
                put("f", buildJsonObject { put("tag_count", buildJsonObject { put("value", 0); put("modifier", "GREATER_THAN") }) })
            }
            val rows = graphQL(server, apiKey, query, variables).path(field, list).jsonArray
            for (row in rows) {
                val o = row.jsonObject
                fun ids(key: String) = (o[key] as? JsonArray).orEmpty().map { it.jsonObject.text("id") }
                out += AITagEvaluation.Item(
                    (if (images) "i" else "s") + o.text("id"),
                    AITagStatsItem(ids("tags"), ids("performers"), ids("galleries"), (o["studio"] as? JsonObject)?.text("id"), isImage = images),
                    title = o.text("title").takeIf { it.isNotBlank() },
                    markerTagIds = (o["scene_markers"] as? JsonArray).orEmpty().flatMap { marker ->
                        val m = marker.jsonObject
                        listOfNotNull((m["primary_tag"] as? JsonObject)?.text("id")) + (m["tags"] as? JsonArray).orEmpty().map { it.jsonObject.text("id") }
                    }.distinct(),
                    date = o.text("date").takeIf { it.isNotBlank() },
                )
            }
            if (rows.size < 500) break
            page += 1
        }
        return out
    }

    private fun graphQL(server: String, apiKey: String, query: String, variables: JsonObject): JsonObject {
        val connection = URL("$server/graphql").openConnection() as HttpURLConnection
        connection.requestMethod = "POST"
        connection.connectTimeout = 15_000
        connection.readTimeout = 120_000
        connection.doOutput = true
        connection.setRequestProperty("Content-Type", "application/json")
        if (apiKey.isNotEmpty()) connection.setRequestProperty("ApiKey", apiKey)
        val body = buildJsonObject { put("query", query); put("variables", variables) }
        connection.outputStream.use { it.write(body.toString().toByteArray()) }
        val text = connection.inputStream.bufferedReader().use { it.readText() }
        val root = Json.parseToJsonElement(text).jsonObject
        check(root["errors"] == null) { "GraphQL: ${root["errors"]}" }
        return root.getValue("data").jsonObject
    }

    private fun JsonObject.path(first: String, second: String): JsonElement = getValue(first).jsonObject.getValue(second)
    private fun JsonObject.text(key: String): String = (this[key] as? JsonPrimitive)?.content.orEmpty()
}
