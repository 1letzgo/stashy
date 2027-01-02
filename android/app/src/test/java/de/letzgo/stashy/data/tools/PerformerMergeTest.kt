package de.letzgo.stashy.data.tools

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** What goes along with `performerMerge`, and how templates find performers again. */
class PerformerMergeTest {
    private fun json(text: String) = Json.parseToJsonElement(text) as JsonObject
    private fun build(destination: String, vararg sources: String) =
        PerformerMergeValues.build(json(destination), sources.map { json(it) })

    @Test fun namesAndAliasesAreKeptOnce() {
        val values = build(
            """{"id":"1","name":"Anna","alias_list":["Annie"]}""",
            """{"id":"2","name":"anna","alias_list":["ANNIE","A. Smith "]}""",
            """{"id":"3","name":"Anna S","alias_list":["a. smith",""]}""",
        )
        assertEquals(json("""{"id":"1","alias_list":["Annie","Anna S","A. Smith"]}"""), values)
    }

    @Test fun gapsTakeTheFirstSourceWithAValue() {
        val values = build(
            """{"id":"1","name":"A","alias_list":["B","C"],"gender":"FEMALE","country":"","height_cm":null,"rating100":80,"favorite":false}""",
            """{"id":"2","name":"B","gender":"MALE","country":null,"height_cm":170,"rating100":20,"details":" ","favorite":false}""",
            """{"id":"3","name":"C","country":"DE","height_cm":180,"details":"Bio","penis_length":12.5,"favorite":true}""",
        )
        assertEquals(json("""{"id":"1","country":"DE","height_cm":170,"penis_length":12.5,"details":"Bio","favorite":true}"""), values)
    }

    @Test fun nothingNewSendsOnlyTheId() {
        val p = """"alias_list":["B"],"urls":["u"],"stash_ids":[{"endpoint":"e","stash_id":"x"}],"gender":"FEMALE","favorite":true,"custom_fields":{"k":"v"}}"""
        assertEquals(json("""{"id":"1"}"""), build("""{"id":"1","name":"A",$p""", """{"id":"2","name":"B",$p"""))
    }

    @Test fun listsAreUnitedAndTheDestinationWinsPerEndpoint() {
        val values = build(
            """{"id":"1","name":"A","alias_list":["B"],"urls":["u1"],"stash_ids":[{"endpoint":"e","stash_id":"x"}],"custom_fields":{"k":1}}""",
            """{"id":"2","name":"B","urls":["u2","u1"],"stash_ids":[{"endpoint":"e","stash_id":"y"},{"endpoint":"f","stash_id":"z"}],"custom_fields":{"k":2,"n":3}}""",
        )
        assertEquals(
            json("""{"id":"1","urls":["u1","u2"],"stash_ids":[{"endpoint":"e","stash_id":"x"},{"endpoint":"f","stash_id":"z"}],"custom_fields":{"partial":{"n":3}}}"""),
            values,
        )
    }

    @Test fun nameAndDisambiguationStay() {
        val values = build("""{"id":"1","name":"Anna"}""", """{"id":"2","name":"Anna","disambiguation":"blonde"}""")
        assertEquals(json("""{"id":"1"}"""), values)
    }

    @Test fun datesNeverEndBeforeTheyStart() {
        val dest = """{"id":"1","name":"A"}"""
        assertEquals(json("""{"id":"1","birthdate":"1980"}"""), build(dest, """{"id":"2","name":"a","birthdate":"1980"}""", """{"id":"3","name":"a","death_date":"1970-01-01"}"""))
        assertEquals(json("""{"id":"1","death_date":"1980-05-01"}"""), build("""{"id":"1","name":"A","birthdate":"1980"}""", """{"id":"2","name":"a","death_date":"1980-05-01"}"""))
        assertEquals(json("""{"id":"1"}"""), build("""{"id":"1","name":"A","death_date":"1970"}""", """{"id":"2","name":"a","birthdate":"1980-05-01"}"""))
    }

    @Test fun theSilhouetteIsNoPicture() {
        assertNull(PerformerMergeValues.ownImage(json("""{"image_path":"http://s/performer/1/image?t=1&default=true"}""")))
        assertEquals("http://s/performer/1/image?t=1", PerformerMergeValues.ownImage(json("""{"image_path":"http://s/performer/1/image?t=1"}""")))
    }

    private fun performer(id: String, name: String, extra: String = "") =
        Json { ignoreUnknownKeys = true }.decodeFromString(MergePerformer.serializer(), """{"id":"$id","name":"$name"$extra}""")

    @Test fun templatesFindPersonsNotNamesakes() {
        val plain = performer("1", "Anna", ""","alias_list":["Bea"],"stash_ids":[{"endpoint":"e","stash_id":"x"}]""")
        val other = performer("2", "Anna", ""","disambiguation":"blonde"""")
        assertEquals("Anna (blonde)", other.name)
        val index = MergeItemIndex(listOf(plain, other))
        fun find(name: String, vararg ids: MergePresetStashId) = index.resolve(MergePresetEntry("99", name, ids.toList()))?.id
        assertEquals("1", find("anna"))
        assertEquals("2", find("Anna (blonde)"))
        assertNull(find("Bea"))
        assertEquals("1", find("Renamed", MergePresetStashId("e", "x")))
        assertNull(find("Anna", MergePresetStashId("e", "other")))
        assertEquals("1", find("Anna", MergePresetStashId("f", "other")))
    }
}
