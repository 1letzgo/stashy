package de.letzgo.stashy.data

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.settings.ServerTaskEntry
import de.letzgo.stashy.ui.filter.canSavePreset
import de.letzgo.stashy.ui.tools.ToolsTab
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Roles of a Stasharr account; plain Stash keeps everything. */
class ServerAccessTest {
    private fun account(role: AccountRole) = AccountRights(isStasharr = true, role = role)
    private val viewer = account(AccountRole.Viewer)
    private val editor = account(AccountRole.Editor)
    private val admin = account(AccountRole.Admin)

    @After fun plainStashAgain() {
        ServerAccess.rights = AccountRights()
        ServerCapabilities.supports032 = false
        ServerCapabilities.supports031 = false
    }

    @Test fun rolesFromTheServer() {
        assertEquals(AccountRole.Admin, AccountRole.from("ADMIN"))
        assertEquals(AccountRole.Editor, AccountRole.from("editor"))
        assertEquals(AccountRole.Viewer, AccountRole.from("VIEWER"))
        assertEquals(AccountRole.Viewer, AccountRole.from("SOMETHING_NEW"))
        assertEquals(AccountRole.Viewer, AccountRole.from(null))
    }

    @Test fun readsTheRootFieldsOfAMutation() {
        assertEquals(listOf("sceneUpdate"), MutationFields.of("mutation U(\$input: SceneUpdateInput!) { sceneUpdate(input: \$input) { id tags { id } } }"))
        assertEquals(listOf("sceneAddO", "tagUpdate"), MutationFields.of("mutation {\n a: sceneAddO(id: 1) { count }\n # no: comment\n b: tagUpdate(input: {id: \"}{\"}) { id } }"))
        assertEquals(emptyList<String>(), MutationFields.of("query Q { findScenes { count } }"))
        assertEquals(emptyList<String>(), MutationFields.of("{ me { role } }"))
        assertEquals(listOf("deleteFiles"), MutationFields.of("# a comment\nmutation DeleteFiles(\$ids: [ID!]!) { deleteFiles(ids: \$ids) }"))
    }

    @Test fun everySharedMutationIsRecognised() {
        val files = File("../../graphql").listFiles { f -> f.extension == "graphql" }.orEmpty()
        val mutations = files.filter { Regex("(?m)^mutation\\b").containsMatchIn(it.readText()) }
        assertTrue(mutations.size > 10)
        for (file in mutations) assertEquals(file.name, 1, MutationFields.of(file.readText()).size)
    }

    private fun allowed(rights: AccountRights, field: String, input: Map<String, Any?>? = null) =
        ServerAccess.allows("mutation M { $field }", input?.let { vars("input" to it) }, rights)

    @Test fun viewersRateAndCountScenesOnly() {
        assertTrue(allowed(viewer, "sceneUpdate", mapOf("id" to "1", "rating100" to 80)))
        assertFalse(allowed(viewer, "sceneUpdate", mapOf("id" to "1", "rating100" to 80, "title" to "x")))
        assertFalse(allowed(viewer, "sceneUpdate"))
        for (f in listOf("sceneAddO", "sceneIncrementO", "sceneDeleteO", "sceneResetO", "sceneAddPlay", "sceneSaveActivity", "sceneResetActivity")) assertTrue(f, allowed(viewer, f))
        for (f in listOf("imageUpdate", "imageIncrementO", "performerUpdate", "saveFilter", "metadataScan", "sceneDestroy", "deleteFiles", "tagCreate")) assertFalse(f, allowed(viewer, f))
    }

    @Test fun editorsChangeEntriesButNoFiles() {
        for (f in listOf("sceneUpdate", "imageUpdate", "performerUpdate", "saveFilter", "metadataScan", "metadataGenerate", "stopJob", "tagsMerge", "performerMerge", "imageDestroy")) assertTrue(f, allowed(editor, f))
        for (f in listOf("deleteFiles", "metadataClean", "metadataCleanGenerated", "backupDatabase", "optimiseDatabase")) assertFalse(f, allowed(editor, f))
        assertTrue(allowed(editor, "imageDestroy", mapOf("id" to "1", "delete_file" to false)))
        assertFalse(allowed(editor, "imageDestroy", mapOf("id" to "1", "delete_file" to true)))
        assertTrue(allowed(admin, "imageDestroy", mapOf("id" to "1", "delete_file" to true)))
    }

    @Test fun queriesAndPlainStashAreNeverHeldBack() {
        assertTrue(ServerAccess.allows("query Q { findScenes { count } }", null, viewer))
        assertTrue(allowed(AccountRights(), "deleteFiles"))
        // No Stasharr, no roles, whatever else is stored.
        assertTrue(allowed(AccountRights(isStasharr = false, role = AccountRole.Viewer), "deleteFiles"))
    }

    @Test fun checkRefusesBeforeSending() {
        ServerAccess.rights = viewer
        assertTrue(runCatching { ServerAccess.check("mutation M { deleteFiles }", null) }.exceptionOrNull() is GraphQLError.Forbidden)
        ServerAccess.rights = admin
        ServerAccess.check("mutation M { deleteFiles }", null)
    }

    @Test fun plainStashOffersEverything() {
        assertEquals(ToolsTab.entries - ToolsTab.MergePerformers, ToolsTab.entries.filter { it in ToolsTab.sorted }) // Stash before 0.31
        ServerCapabilities.supports031 = true
        assertEquals(ToolsTab.entries.toSet(), ToolsTab.sorted.toSet())
        assertEquals(ServerTaskEntry.entries, ServerTaskEntry.available)
        // Insights, Discover, Library.
        assertEquals(listOf(ToolsTab.Overview, ToolsTab.HotOrNot, ToolsTab.Filters), ToolsTab.groups.map { it.second.first() })
        assertTrue(canSavePreset("7"))
        assertTrue(ServerAccess.canDeleteScenes && ServerAccess.canDownload)
    }

    @Test fun viewersSeeOnlyWhatTheyMayUse() {
        ServerAccess.rights = viewer
        assertEquals(setOf(ToolsTab.Overview, ToolsTab.TopLists, ToolsTab.OCount, ToolsTab.Timeline, ToolsTab.RateMe), ToolsTab.sorted.toSet())
        assertTrue(ToolsTab.groups.all { it.second.isNotEmpty() })
        assertFalse(canSavePreset("7"))
        assertFalse(ServerAccess.canDeleteScenes)
    }

    @Test fun editorsSeeEverythingButMaintenanceAndSceneDelete() {
        ServerCapabilities.supports031 = true
        ServerAccess.rights = editor
        assertEquals(ToolsTab.entries.toSet(), ToolsTab.sorted.toSet())
        assertEquals(ServerTaskEntry.entries - ServerTaskEntry.Maintenance, ServerTaskEntry.available)
        assertFalse(ServerAccess.canDeleteScenes)
        assertTrue(canSavePreset("7"))
    }

    @Test fun folderFilterNeedsTheFolderList() {
        fun keys() = FilterMode.entries.flatMap { mode -> FilterFieldCatalog.addableFields(mode, emptySet()).map { it.key } }
        ServerCapabilities.supports032 = true
        val all = keys()
        ServerAccess.rights = viewer.copy(canListFolders = false)
        val hidden = all.toSet() - keys().toSet()
        assertTrue(hidden.toString(), hidden.isNotEmpty() && hidden.all { it == "folder" || it == "parent_folder" })
    }

    // MARK: - Answers about the account

    @Test fun plainStashDoesNotKnowMe() {
        val body = """{"errors":[{"message":"Cannot query field \"me\" on type \"Query\".","extensions":{"code":"GRAPHQL_VALIDATION_FAILED"}}],"data":null}"""
        assertEquals(AccountRightsParser.Me.PlainStash, AccountRightsParser.me(body))
    }

    @Test fun readsRoleAndDownloadRight() {
        assertEquals(AccountRightsParser.Me.Account(AccountRole.Editor, true), AccountRightsParser.me("""{"data":{"me":{"role":"EDITOR","can_download":true}}}"""))
        assertEquals(AccountRightsParser.Me.Account(AccountRole.Viewer, false), AccountRightsParser.me("""{"data":{"me":{"role":"VIEWER","can_download":false}}}"""))
        assertEquals(AccountRightsParser.Me.Account(AccountRole.Viewer, false), AccountRightsParser.me("""{"data":{"me":null}}"""))
    }

    @Test fun anUnusableAnswerChangesNothing() {
        for (body in listOf("", "<html>502</html>", "{}", """{"data":null}""", """{"errors":[{"message":"database is locked"}],"data":null}"""))
            assertEquals(body, AccountRightsParser.Me.Unknown, AccountRightsParser.me(body))
    }

    @Test fun readsTypeAndRefusal() {
        assertTrue(AccountRightsParser.hasType("""{"data":{"__type":{"name":"ScenePart"}}}"""))
        assertFalse(AccountRightsParser.hasType("""{"data":{"__type":null}}"""))
        assertTrue(AccountRightsParser.isRefused("""{"errors":[{"message":"forbidden: your account is restricted"}],"data":null}"""))
        assertFalse(AccountRightsParser.isRefused("""{"data":{"findFolders":{"count":3}}}"""))
    }

    @Test fun loginAnswers() {
        assertNull(ServerConnection.loginFailure(200, null))
        assertEquals(tr(R.string.error_login_two_step), ServerConnection.loginFailure(401, "needed"))
        assertEquals(tr(R.string.hint_too_many_attempts_try_again, 42), ServerConnection.loginFailure(429, null, "42"))
        assertEquals(tr(R.string.hint_too_many_attempts_try_again, 60), ServerConnection.loginFailure(429, null))
        assertEquals(tr(R.string.hint_login_failed_server_returned_status, 401), ServerConnection.loginFailure(401, null))
    }
}
