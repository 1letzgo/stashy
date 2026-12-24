package de.letzgo.stashy.data

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/** iOS `GroupEditFields` — what the group edit sheet needs beyond the list fields. */
@Serializable
data class GroupEditFields(
    val aliases: String? = null,
    val duration: Int? = null,
    val director: String? = null,
    val urls: List<String>? = null,
    val studio: IdName? = null,
    val tags: List<IdName>? = null,
    @SerialName("containing_groups") val containingGroups: List<ContainingGroupEntry>? = null,
)

/** iOS `GroupDurationText` — a group's duration (seconds on the server) as `h:mm:ss` text. */
object GroupDurationText {
    sealed interface Parsed {
        /** [value] null = left empty, which clears the duration. */
        data class Seconds(val value: Int?) : Parsed
        data object Invalid : Parsed
    }

    fun format(seconds: Int?): String {
        if (seconds == null || seconds <= 0) return ""
        val h = seconds / 3600
        val m = (seconds % 3600) / 60
        val s = seconds % 60
        fun two(n: Int) = n.toString().padStart(2, '0')
        return if (h > 0) "$h:${two(m)}:${two(s)}" else "$m:${two(s)}"
    }

    /** `90` = minutes, `1:30` = m:ss, `1:30:00` = h:mm:ss. Beyond GraphQL's 32-bit Int is invalid. */
    fun parse(text: String): Parsed {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return Parsed.Seconds(null)
        val parts = trimmed.split(":").map { it.toIntOrNull()?.takeIf { n -> n >= 0 } ?: return Parsed.Invalid }
        val weights = when (parts.size) {
            1 -> listOf(60L)
            2 -> listOf(60L, 1L)
            3 -> listOf(3600L, 60L, 1L)
            else -> return Parsed.Invalid
        }
        val total = parts.zip(weights) { value, weight -> value * weight }.sum()
        return if (total > Int.MAX_VALUE) Parsed.Invalid else Parsed.Seconds(total.toInt())
    }
}

/** What Save does with the back cover. */
sealed interface BackCoverChange {
    data object Keep : BackCoverChange
    data object Remove : BackCoverChange
    data class Replace(val dataURL: String) : BackCoverChange
}

/** iOS `EditGroupSheet.save()` — builds the `GroupUpdateInput`; a null value clears the field. */
object GroupEditing {
    private fun trimmed(text: String?): String? = text?.trim()?.takeIf { it.isNotEmpty() }

    /**
     * [extra] is null when the fields beyond the list ones could not be loaded: they are then left
     * out, so saving never wipes aliases, studio, tags … that the sheet did not know.
     */
    fun input(
        id: String, name: String, date: String?, synopsis: String?, rating100: Int?,
        extra: GroupEditFields?,
        frontCover: String? = null,
        backCover: BackCoverChange = BackCoverChange.Keep,
    ): Map<String, Any?> = buildMap {
        put("id", id)
        put("name", name.trim())
        put("date", trimmed(date))
        put("synopsis", trimmed(synopsis))
        put("rating100", rating100?.coerceIn(0, 100))
        if (extra != null) {
            put("aliases", trimmed(extra.aliases))
            put("duration", extra.duration)
            put("director", trimmed(extra.director))
            put("studio_id", extra.studio?.id)
            put("tag_ids", extra.tags.orEmpty().map { it.id })
            put("urls", extra.urls.orEmpty().mapNotNull(::trimmed))
            put("containing_groups", extra.containingGroups.orEmpty().map { mapOf("group_id" to it.group.id, "description" to trimmed(it.description)) })
        }
        if (frontCover != null) put("front_image", frontCover)
        when (backCover) {
            BackCoverChange.Keep -> Unit
            BackCoverChange.Remove -> put("back_image", null)
            is BackCoverChange.Replace -> put("back_image", backCover.dataURL)
        }
    }

    /** Whether the containing groups differ as sent (trimmed), so a stray space is no move. */
    fun hierarchyChanged(before: List<ContainingGroupEntry>, after: List<ContainingGroupEntry>): Boolean {
        fun sent(list: List<ContainingGroupEntry>) = list.map { it.group.id to trimmed(it.description) }
        return sent(before) != sent(after)
    }
}
