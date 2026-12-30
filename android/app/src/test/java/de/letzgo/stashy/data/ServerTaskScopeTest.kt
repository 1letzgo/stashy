package de.letzgo.stashy.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** #30: a chosen scope is sent as chosen or not at all, never as the whole library. */
class ServerTaskScopeTest {
    private val library = listOf("/data/movies", "/data/clips/")
    private val base = mapOf<String, Any>("covers" to true)

    private fun inside(path: String, folder: String) = ServerPath(path).isInside(ServerPath(folder))
    private fun input(scope: ServerTaskScope, kind: ServerTaskKind = ServerTaskKind.Scan, roots: List<String> = library, supports031: Boolean = true) =
        scope.addTo(base, kind, roots, supports031)
    private inline fun <reified T : ServerTaskScope.Failure> refuses(noinline block: () -> Unit): T = assertThrows(T::class.java, block)

    @Test fun pathsAreComparedPartByPart() {
        assertTrue(inside("/data/movies/a", "/data/movies"))
        assertTrue(inside("/data/movies", "/data/movies/"))
        assertTrue(inside("/data//movies/./a", "/data/movies"))
        assertTrue(inside("/anything", "/"))
        assertFalse(inside("/data/movies2", "/data/movies"))
        assertFalse(inside("/data", "/data/movies"))
        assertFalse(inside("/Data/Movies/a", "/data/movies"))
        assertFalse(inside("/data/movies/../private", "/data/movies"))
        assertFalse(inside("data/movies/a", "/data/movies"))
        assertFalse(inside("", "/"))
        assertFalse(inside("/data", ""))
    }

    @Test fun windowsPathsIgnoreCaseAndSlashStyle() {
        assertTrue(inside("c:\\Media\\Clips", "C:/media"))
        assertTrue(inside("\\\\NAS\\Media\\a", "\\\\nas\\media"))
        assertFalse(inside("D:\\Media", "C:\\Media"))
        // On Linux a backslash is part of the name.
        assertFalse(inside("/data/movies\\a", "/data/movies"))
        assertEquals("Clips", ServerPath("c:\\Media\\Clips").name)
        assertEquals("movies\\a", ServerPath("/data/movies\\a").name)
        assertEquals("/", ServerPath("/").name)
    }

    @Test fun composedAndDecomposedNamesAreTheSame() {
        assertTrue(inside("/data/Mu\u0308nchen/a", "/data/M\u00fcnchen"))
        // Sent exactly as the server named it.
        val raw = "/data/movies/Mu\u0308nchen"
        assertEquals(listOf(raw), input(ServerTaskScope.Folders(listOf(raw)))["paths"])
    }

    @Test fun libraryAddsNothing() {
        ServerTaskKind.entries.forEach { assertEquals(base, input(ServerTaskScope.Library, it, roots = emptyList())) }
    }

    @Test fun foldersAreSentAsPaths() {
        val folders = listOf("/data/movies/a", "/data/clips")
        listOf(ServerTaskKind.Scan, ServerTaskKind.Generate).forEach {
            assertEquals(base + ("paths" to folders), input(ServerTaskScope.Folders(folders), it))
        }
        // Scan by folder works on older servers too.
        assertEquals(folders, input(ServerTaskScope.Folders(folders), supports031 = false)["paths"])
    }

    @Test fun anEmptyChoiceIsRefused() {
        refuses<ServerTaskScope.Failure.EmptySelection> { input(ServerTaskScope.Folders(emptyList())) }
        refuses<ServerTaskScope.Failure.EmptySelection> { input(ServerTaskScope.OneScene(" ", "x"), ServerTaskKind.Generate) }
        refuses<ServerTaskScope.Failure.SceneHasNoFile> { input(ServerTaskScope.Files(emptyList())) }
    }

    @Test fun oneFolderOutsideTheLibraryRefusesAll() {
        val f = refuses<ServerTaskScope.Failure.OutsideLibrary> { input(ServerTaskScope.Folders(listOf("/data/movies", "/data/old")), ServerTaskKind.Generate) }
        assertEquals(listOf("/data/old"), f.paths)
        refuses<ServerTaskScope.Failure.OutsideLibrary> { input(ServerTaskScope.Folders(listOf("")), ServerTaskKind.Generate) }
        refuses<ServerTaskScope.Failure.OutsideLibrary> { input(ServerTaskScope.Folders(listOf("/data/movies")), roots = emptyList()) }
        // A folder above the library is not part of it.
        refuses<ServerTaskScope.Failure.OutsideLibrary> { input(ServerTaskScope.Folders(listOf("/data"))) }
        refuses<ServerTaskScope.Failure.OutsideLibrary> { input(ServerTaskScope.Files(listOf("/elsewhere/a.mp4"))) }
    }

    @Test fun generateByFolderNeeds031() {
        refuses<ServerTaskScope.Failure.NeedsStash031> { input(ServerTaskScope.Folders(listOf("/data/movies")), ServerTaskKind.Generate, supports031 = false) }
    }

    @Test fun oneSceneGoesByIdOrByFiles() {
        assertEquals(base + ("sceneIDs" to listOf("7")), input(ServerTaskScope.OneScene("7", "x"), ServerTaskKind.Generate, roots = emptyList(), supports031 = false))
        val files = listOf("/data/movies/a.mp4", "/data/clips/b.mp4")
        assertEquals(base + ("paths" to files), input(ServerTaskScope.Files(files)))
    }

    @Test fun aScopeTheTaskCannotTakeIsRefused() {
        refuses<ServerTaskScope.Failure.Unsupported> { input(ServerTaskScope.OneScene("7", "x"), ServerTaskKind.Scan) }
        refuses<ServerTaskScope.Failure.Unsupported> { input(ServerTaskScope.Files(listOf("/data/movies/a.mp4")), ServerTaskKind.Generate) }
        listOf(ServerTaskScope.Folders(listOf("/data/movies")), ServerTaskScope.OneScene("7", "x"), ServerTaskScope.Files(listOf("/data/movies/a"))).forEach {
            refuses<ServerTaskScope.Failure.Unsupported> { input(it, ServerTaskKind.AutoTag) }
        }
    }

    @Test fun autoTagForOnePerformerSendsExactlyThisOne() {
        val wholeLibrary = mapOf<String, Any>("performers" to listOf("*"), "studios" to listOf("*"), "tags" to listOf("*"), "paths" to listOf("/media"))
        listOf(emptyMap(), wholeLibrary).forEach {
            assertEquals(mapOf("performers" to listOf("42")), ServerTaskScope.OnePerformer("42").addTo(it, ServerTaskKind.AutoTag, emptyList(), supports031 = true))
        }
    }

    @Test fun autoTagForOnePerformerTakesOnlyARealId() {
        listOf("", " ", "*", " 42", "4 2", "42\n", "-1", "4*", "abc", "\u0664\u0662").forEach {
            refuses<ServerTaskScope.Failure.Unsupported> { input(ServerTaskScope.OnePerformer(it), ServerTaskKind.AutoTag) }
        }
        listOf(ServerTaskKind.Scan, ServerTaskKind.Generate).forEach {
            refuses<ServerTaskScope.Failure.Unsupported> { input(ServerTaskScope.OnePerformer("42"), it) }
        }
    }

    @Test fun aFolderReplacesTheChosenOnesInsideIt() {
        assertEquals(listOf("/a/x"), ServerTaskScope.toggled(emptyList(), "/a/x"))
        assertEquals(listOf("/a2", "/a"), ServerTaskScope.toggled(listOf("/a/x", "/a2", "/a/y"), "/a"))
        assertEquals(listOf("/b"), ServerTaskScope.toggled(listOf("/a", "/b"), "/a"))
        assertTrue(ServerTaskScope.isCovered("/a/x", listOf("/a")))
        assertFalse(ServerTaskScope.isCovered("/a", listOf("/a")))
        assertFalse(ServerTaskScope.isCovered("/a2", listOf("/a")))
    }

    @Test fun anUnreadableFolderShowsNoForeignFolders() {
        // Stash answers with the parent's folders then.
        assertEquals(emptyList<String>(), ServerFolders.inside("/data/movies", listOf("/data/movies", "/data/clips")))
        assertEquals(listOf("/data/movies/a"), ServerFolders.inside("/data/movies", listOf("/data/movies/a")))
    }

    @Test fun aSceneHasNoImageOptions() {
        val scene = ServerTaskScope.OneScene("7", "x")
        val kind = ServerTaskKind.Generate
        val selection = mapOf("covers" to true, "imageThumbnails" to true, "overwrite" to true)
        assertEquals(mapOf("covers" to true, "overwrite" to true), kind.selection(selection, scene))
        assertEquals(selection, kind.selection(selection, ServerTaskScope.Library))
        // Only image options ticked: nothing to do for a scene.
        assertFalse(kind.canStart(kind.selection(mapOf("imageThumbnails" to true), scene)))
    }
}
