package de.letzgo.stashy.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class GroupEditingTest {
    private fun parent(id: String, description: String? = null) = ContainingGroupEntry(GroupStub(id, "G$id"), description)

    @Test fun formatsDurations() {
        assertEquals("", GroupDurationText.format(null))
        assertEquals("", GroupDurationText.format(0))
        assertEquals("1:05", GroupDurationText.format(65))
        assertEquals("1:30:09", GroupDurationText.format(5409))
    }

    @Test fun parsesDurations() {
        fun seconds(text: String) = (GroupDurationText.parse(text) as GroupDurationText.Parsed.Seconds).value
        assertNull(seconds("  "))
        assertEquals(5400, seconds("90")) // one number = minutes
        assertEquals(65, seconds("1:05"))
        assertEquals(5409, seconds(" 1:30:09 "))
        listOf("abc", "-5", "1:", ":30", "1:2:3:4", "1:-2", "2147483647", "99999999999").forEach {
            assertEquals(it, GroupDurationText.Parsed.Invalid, GroupDurationText.parse(it))
        }
    }

    @Test fun fieldsThatWereNotLoadedAreNotSent() {
        val input = GroupEditing.input("7", " Box ", "", "  ", 140, extra = null)
        assertEquals(mapOf("id" to "7", "name" to "Box", "date" to null, "synopsis" to null, "rating100" to 100), input)
    }

    @Test fun loadedFieldsAreSentTrimmedOrCleared() {
        val extra = GroupEditFields(
            aliases = " a, b ", duration = 60, director = " ", urls = listOf(" https://x.y ", ""), studio = IdName("3", "S"),
            tags = listOf(IdName("1", "T"), IdName("2", "U")), containingGroups = listOf(parent("9", " Part 1 "), parent("8", " ")),
        )
        val input = GroupEditing.input("7", "Box", "2020-01-02", "text", null, extra)
        assertEquals("a, b", input["aliases"])
        assertEquals(60, input["duration"])
        assertTrue("director" in input && input["director"] == null)
        assertEquals("3", input["studio_id"])
        assertEquals(listOf("1", "2"), input["tag_ids"])
        assertEquals(listOf("https://x.y"), input["urls"])
        assertEquals(listOf(mapOf("group_id" to "9", "description" to "Part 1"), mapOf("group_id" to "8", "description" to null)), input["containing_groups"])
        assertFalse("front_image" in input || "back_image" in input)

        val cleared = GroupEditing.input("7", "Box", null, null, null, GroupEditFields())
        assertTrue("studio_id" in cleared && cleared["studio_id"] == null)
        assertTrue("duration" in cleared && cleared["duration"] == null)
        assertEquals(emptyList<String>(), cleared["tag_ids"])
    }

    @Test fun coversAreSentOnlyWhenChanged() {
        fun input(front: String?, back: BackCoverChange) = GroupEditing.input("7", "Box", null, null, null, null, front, back)
        assertEquals("data:f", input("data:f", BackCoverChange.Keep)["front_image"])
        assertFalse("back_image" in input("data:f", BackCoverChange.Keep))
        val removed = input(null, BackCoverChange.Remove)
        assertTrue("back_image" in removed && removed["back_image"] == null)
        assertEquals("data:b", input(null, BackCoverChange.Replace("data:b"))["back_image"])
    }

    @Test fun hierarchyChangeIgnoresSpaces() {
        assertFalse(GroupEditing.hierarchyChanged(listOf(parent("1", "a")), listOf(parent("1", " a "))))
        assertFalse(GroupEditing.hierarchyChanged(listOf(parent("1")), listOf(parent("1", ""))))
        assertTrue(GroupEditing.hierarchyChanged(listOf(parent("1")), listOf(parent("2"))))
    }
}
