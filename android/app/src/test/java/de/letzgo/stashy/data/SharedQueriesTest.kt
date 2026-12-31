package de.letzgo.stashy.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** The shared `graphql/` documents and the slim picker queries. */
class SharedQueriesTest {
    private val folder = File("../../graphql")
    private fun raw(name: String) = File(folder, "$name.graphql").readText().lines().filterNot { it.trim().startsWith("#") }.joinToString("\n")
    private fun spreads(text: String) = Regex("""\.\.\.\s*(\w+)""").findAll(text).map { it.groupValues[1] }.toSet()

    @Test fun everySpreadHasItsFragment() {
        val files = folder.listFiles { f -> f.extension == "graphql" }.orEmpty()
        assertTrue(files.size > 20)
        for (file in files) for (name in spreads(raw(file.nameWithoutExtension)) - "on") {
            assertTrue("${file.name}: $name", File(folder, "fragment_$name.graphql").exists())
        }
    }

    @Test fun sceneQueriesRunOnServersWithoutCustomFields() {
        assertFalse(raw("fragment_SceneFields").contains("custom_fields"))
        assertFalse(raw("fragment_SceneListFields").contains("custom_fields"))
        assertTrue(raw("findSceneCustomFields").contains("custom_fields"))
    }

    @Test fun sceneQueriesCountNothingPerPerformer() {
        for (name in listOf("fragment_SceneFields", "fragment_SceneListFields", "findSceneMarkers")) {
            assertEquals(name, emptySet<String>(), spreads(raw(name)) - "SceneFields")
            val performers = Regex("""performers\s*\{([^}]*)\}""").find(raw(name))!!.groupValues[1]
            assertFalse(name, performers.contains("count"))
        }
    }

    @Test fun pickerDocumentAsksOnlyForItsFields() {
        assertEquals(
            "query TagsPicker(\$filter: FindFilterType, \$tag_filter: TagFilterType) { " +
                "findTags(filter: \$filter, tag_filter: \$tag_filter) { tags { id name scene_count } } }",
            PickerQueries.Tags.document("id name scene_count"),
        )
        assertEquals("GroupsPicker", GraphQL.operationName(PickerQueries.Groups.document()))
    }

    @Test fun everyTagContextLoadsTheCountItShows() {
        val json = """{"id":"1","name":"a","scene_count":1,"performer_count":2,"gallery_count":3,"image_count":4,"scene_marker_count":5,"group_count":6}"""
        val tag = GraphQL.decode(Tag.serializer(), kotlinx.serialization.json.Json.parseToJsonElement(json))
        val expected = kotlinx.serialization.json.Json.parseToJsonElement(json) as kotlinx.serialization.json.JsonObject
        for (context in TagCountContext.entries) assertEquals(context.name, expected[context.countField].toString(), context.count(tag).toString())
    }
}
