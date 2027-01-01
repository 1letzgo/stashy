package de.letzgo.stashy.data

import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class TabConfigLogicTest {
    /** JSON as iOS `JSONEncoder` writes `[HomeRowConfig]`. */
    private val iosHomeRows = """
        [{"id":"A1B2C3D4-0000-0000-0000-000000000001","title":"x","isEnabled":true,"sortOrder":1,"type":"statistics"},
         {"id":"A1B2C3D4-0000-0000-0000-000000000002","title":"y","isEnabled":false,"sortOrder":0,"type":"lastAdded3Min"},
         {"id":"A1B2C3D4-0000-0000-0000-000000000003","title":"dup","isEnabled":true,"sortOrder":2,"type":"statistics"},
         {"id":"A1B2C3D4-0000-0000-0000-000000000004","title":"z","isEnabled":true,"sortOrder":3,"type":"someFutureRow"}]
    """.trimIndent()

    @Test fun decodesIosHomeRowsLeniently() {
        val rows = TabConfigLogic.decodeLenient(iosHomeRows, HomeRowConfig.serializer())!!
        assertEquals(3, rows.size) // unknown type dropped
        assertEquals(HomeRowType.Statistics, rows[0].type)
        assertNull(TabConfigLogic.decodeLenient("not json", HomeRowConfig.serializer()))
    }

    @Test fun normalizesHomeRowsLikeIos() {
        val decoded = TabConfigLogic.decodeLenient(iosHomeRows, HomeRowConfig.serializer())
        val (rows, changed) = TabConfigLogic.normalizeHomeRows(decoded, promoteLastPlayed = true)
        assertTrue(changed)
        assertEquals(rows.map { it.type }.toSet().size, rows.size) // deduped
        assertEquals(HomeRowType.LastPlayed, rows.first().type) // promoted and enabled
        assertTrue(rows.first().isEnabled)
        assertEquals(rows.indices.toList(), rows.map { it.sortOrder })
        assertTrue(rows.all { it.title == it.type.defaultTitle })
        assertTrue(rows.none { it.type.isRetired }) // retired rows are not added any more
        assertFalse(rows.first { it.type == HomeRowType.LastAdded3Min }.isEnabled) // a disabled current row stays
        assertTrue(rows.any { it.type == HomeRowType.Channels })
        assertEquals(1, rows.count { it.type == HomeRowType.Recommendations })
        assertEquals(1, rows.count { it.type == HomeRowType.ForgottenFavorites })
    }

    @Test fun defaultHomeRowsMatchIos() {
        val rows = TabConfigLogic.defaultHomeRows()
        assertEquals(10, rows.size)
        // For You sits right below Last Played, Forgotten Favorites below For You (iOS `ensure…Row`).
        assertEquals(listOf(HomeRowType.LastPlayed, HomeRowType.Recommendations, HomeRowType.ForgottenFavorites, HomeRowType.Statistics, HomeRowType.LastAdded3Min), rows.take(5).map { it.type })
        assertFalse(rows.first { it.type == HomeRowType.Random }.isEnabled)
    }

    @Test fun encodesHomeRowsWithIosKeys() {
        val json = Json.encodeToString(ListSerializer(HomeRowConfig.serializer()), TabConfigLogic.defaultHomeRows().take(1))
        val obj = Json.parseToJsonElement(json).jsonArray[0].jsonObject
        assertEquals(setOf("id", "title", "isEnabled", "sortOrder", "type"), obj.keys)
        assertEquals("lastPlayed", obj["type"]!!.jsonPrimitive.content)
    }

    private val iosCustomRows = """
        [{"id":"ROW-A","title":"Scenes - Best","isEnabled":true,"sortOrder":0,"type":"customFilter","filterMode":"SCENES","filterId":"12"},
         {"id":"ROW-B","title":"My people","isEnabled":false,"sortOrder":1,"type":"customFilter","filterMode":"PERFORMERS","sortRaw":"nameAsc"},
         {"id":"ROW-C","title":"old","isEnabled":true,"sortOrder":2,"type":"topRating3Min"},
         {"id":"ROW-D","title":"old","isEnabled":false,"sortOrder":3,"type":"topCounter3Min"}]
    """.trimIndent()

    @Test fun customRowsSurviveLoading() {
        val decoded = TabConfigLogic.decodeLenient(iosCustomRows, HomeRowConfig.serializer())
        val (rows, changed) = TabConfigLogic.normalizeHomeRows(decoded, promoteLastPlayed = false)
        assertTrue(changed)
        val custom = rows.filter { it.type == HomeRowType.CustomFilter }
        assertEquals(listOf("ROW-A", "ROW-B"), custom.map { it.id }) // same type, no duplicates
        assertEquals(listOf("Scenes - Best", "My people"), custom.map { it.title }) // own titles kept
        assertEquals(listOf(FilterMode.Scenes, FilterMode.Performers), custom.map { it.contentMode })
        assertEquals(listOf("ROW-A", "ROW-B"), custom.map { it.storeKey })
        assertTrue(rows.any { it.type == HomeRowType.TopRating3Min }) // retired but in use
        assertTrue(rows.none { it.type == HomeRowType.TopCounter3Min }) // retired and off
        assertEquals(rows.indices.toList(), rows.map { it.sortOrder })
        // Loading the result again changes nothing.
        assertFalse(TabConfigLogic.normalizeHomeRows(rows, promoteLastPlayed = false).second)
    }

    @Test fun customRowsEncodeWithIosKeys() {
        val rows = TabConfigLogic.decodeLenient(iosCustomRows, HomeRowConfig.serializer())!!
        val json = Json.parseToJsonElement(Json.encodeToString(ListSerializer(HomeRowConfig.serializer()), rows)).jsonArray.map { it.jsonObject }
        assertEquals(setOf("id", "title", "isEnabled", "sortOrder", "type", "filterMode", "filterId"), json[0].keys)
        assertEquals(setOf("id", "title", "isEnabled", "sortOrder", "type", "filterMode", "sortRaw"), json[1].keys)
        assertEquals("customFilter", json[0]["type"]!!.jsonPrimitive.content)
        assertEquals("SCENES", json[0]["filterMode"]!!.jsonPrimitive.content)
    }

    @Test fun addsAndRemovesCustomRows() {
        val start = TabConfigLogic.defaultHomeRows()
        val added = TabConfigLogic.addCustomRow(start, "Studios - Name", FilterMode.Studios, filterId = null, sortRaw = "nameAsc")
        val row = added.last()
        assertEquals(start.size + 1, added.size)
        assertEquals(start.size, row.sortOrder)
        assertTrue(row.isEnabled)
        assertEquals("STUDIOS", row.filterMode)
        assertEquals(start, TabConfigLogic.removeCustomRow(added, row.id))
        assertEquals(start, TabConfigLogic.removeCustomRow(start, start[2].id)) // a built-in row stays
    }

    @Test fun switchedOffRetiredRowLeavesTheList() {
        fun row(type: HomeRowType, on: Boolean, order: Int) = HomeRowConfig(title = "", isEnabled = on, sortOrder = order, type = type)
        val rows = listOf(row(HomeRowType.MostViewed3Min, false, 0), row(HomeRowType.TopRating3Min, true, 1), row(HomeRowType.Random, false, 2))
        val kept = TabConfigLogic.droppingRetired(rows)
        assertEquals(listOf(HomeRowType.TopRating3Min, HomeRowType.Random), kept.map { it.type })
        assertEquals(listOf(0, 1), kept.map { it.sortOrder })
    }

    @Test fun tabConfigUsesSortOptionKeyAndMigrates() {
        val legacy = """[{"id":"scenes","isVisible":true,"sortOrder":3,"sortOption":"date"},
            {"id":"downloads","isVisible":true,"sortOrder":4},{"id":"dashboard","isVisible":false,"sortOrder":5},{"id":"home","isVisible":true,"sortOrder":1}]"""
        val (tabs, save) = TabConfigLogic.normalizeTabs(TabConfigLogic.decodeLenient(legacy, TabConfig.serializer()))
        assertTrue(save)
        assertEquals("dateDesc", tabs.first { it.id == AppTab.Scenes }.defaultSortOption)
        assertFalse(tabs.first { it.id == AppTab.Downloads }.isVisible)
        assertTrue(tabs.first { it.id == AppTab.Dashboard }.isVisible)
        assertEquals(TabConfigLogic.defaultTabs().map { it.id }.toSet(), tabs.map { it.id }.toSet())
        val encoded = Json.encodeToString(TabConfig.serializer(), tabs.first { it.id == AppTab.Scenes })
        assertTrue(encoded.contains("\"sortOption\":\"dateDesc\""))
        assertFalse(encoded.contains("defaultFilterId")) // nil fields omitted like Swift
    }

    @Test fun syncsChannelItems() {
        val current = listOf(HomeChannelItemConfig("2", HomeChannelSourceKind.Scenes, false, 0), HomeChannelItemConfig("9", HomeChannelSourceKind.Scenes, true, 1))
        val filters = listOf(Triple("2", "Zeta", "SCENES"), Triple("3", "alpha", "IMAGES"), Triple("4", "Perf", "PERFORMERS"))
        val result = TabConfigLogic.syncChannelItems(current, filters)
        assertEquals(listOf("scenes.2", "clips.3"), result.map { it.id })
        assertFalse(result[0].isEnabled) // existing choice kept
        assertEquals(listOf(0, 1), result.map { it.sortOrder })
    }

    @Test fun reelsModesGetMissingModes() {
        val (modes, changed) = TabConfigLogic.normalizeReelsModes(listOf(ReelsModeConfig(type = ReelsModeType.Markers, isEnabled = true, sortOrder = 0)))
        assertTrue(changed)
        assertEquals(ReelsModeType.entries.size, modes.size)
        assertEquals("dateDesc", modes.first { it.type == ReelsModeType.Pics }.defaultSortOption)
    }

    @Test fun moveAndLabels() {
        assertEquals(listOf("b", "c", "a"), TabConfigLogic.move(listOf("a", "b", "c"), 0, 2))
        assertEquals("Immediately", TabConfigLogic.playCountThresholdLabel(0.0))
        assertEquals("30 s", TabConfigLogic.playCountThresholdLabel(30.0))
        assertEquals("2 min", TabConfigLogic.playCountThresholdLabel(120.0))
        assertEquals("2×", TabConfigLogic.holdSpeedLabel(2.0))
        assertEquals("2.5×", TabConfigLogic.holdSpeedLabel(2.5))
        assertEquals("Off", TabConfigLogic.holdSpeedLabel(0.0))
        assertEquals(listOf(0.0, 1.5, 2.0), de.letzgo.stashy.ui.player.PlayerSettings.holdSpeedOptions.take(3))
    }

    @Test fun parsesServerAddresses() {
        assertEquals(ServerAddress.Parsed("192.168.1.10", "9999", "/stash"), ServerAddress.parse("http://192.168.1.10:9999/stash/"))
        assertEquals(ServerAddress.Parsed("stash.example.com", null, null), ServerAddress.parse("stash.example.com"))
        assertEquals(ServerProtocol.HTTPS to "x.y", ServerAddress.detectProtocol(" HTTPS://x.y "))
        assertEquals("http://h:9999/s", ServerAddress.baseURL("h:9999/s", ServerProtocol.HTTP))
    }

    @Test fun sanitizesWebUiSavedFilter() {
        val raw = Json.parseToJsonElement("""
            {"tags":{"value":{"items":[{"id":"5","label":"x"}],"excluded":[{"id":"7","label":"y"}],"depth":-1},"modifier":"INCLUDES"},
             "performers":{"value":{"items":[],"excluded":[]},"modifier":"INCLUDES"},
             "organized":{"value":"true","modifier":"EQUALS"},
             "rating100":{"value":{"value":"60"},"modifier":"GREATER_THAN"},
             "sort":"date"}
        """).jsonObject
        val out: JsonObject = FilterMapper.sanitize(raw)
        val tags = out["tags"]!!.jsonObject
        assertEquals(listOf("5"), tags["value"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertEquals(listOf("7"), tags["excludes"]!!.jsonArray.map { it.jsonPrimitive.content })
        assertEquals("-1", tags["depth"]!!.jsonPrimitive.content)
        assertFalse(out.containsKey("performers")) // empty "Any" criterion dropped
        assertEquals("true", out["organized"]!!.jsonPrimitive.content)
        assertEquals(60, out["rating100"]!!.jsonObject["value"]!!.jsonPrimitive.content.toInt())
        assertFalse(out.containsKey("sort"))
    }
}
