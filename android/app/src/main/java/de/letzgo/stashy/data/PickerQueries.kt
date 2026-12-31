package de.letzgo.stashy.data

import kotlinx.serialization.KSerializer
import kotlinx.serialization.builtins.ListSerializer
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject

/**
 * Slim list queries for the pickers. Every count is a database query per entry on the server,
 * so a picker asks only for what its rows show (`findTags` & co. carry all counts).
 */
enum class PickerQueries(val field: String, val listField: String, val filterVar: String, private val filterType: String) {
    Performers("findPerformers", "performers", "performer_filter", "PerformerFilterType"),
    Studios("findStudios", "studios", "studio_filter", "StudioFilterType"),
    Tags("findTags", "tags", "tag_filter", "TagFilterType"),
    Groups("findGroups", "groups", "group_filter", "GroupFilterType");

    fun document(fields: String = "id name"): String =
        "query ${name}Picker(\$filter: FindFilterType, \$$filterVar: $filterType) { " +
            "$field(filter: \$filter, $filterVar: \$$filterVar) { $listField { $fields } } }"

    /** The raw rows with [fields]. */
    suspend fun rows(filter: JsonObject, entityFilter: JsonObject? = null, fields: String = "id name"): JsonArray {
        val variables = buildJsonObject {
            put("filter", filter)
            if (entityFilter != null) put(filterVar, entityFilter)
        }
        return GraphQL.data(document(fields), variables)[field].obj?.get(listField).arr ?: JsonArray(emptyList())
    }

    suspend fun <T> load(item: KSerializer<T>, filter: FindFilter, fields: String): List<T> =
        GraphQL.decode(ListSerializer(item), rows(filter.json(), fields = fields))
}
