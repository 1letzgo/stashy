package de.letzgo.stashy.data

import de.letzgo.stashy.data.tools.RateMeLogic
import de.letzgo.stashy.data.tools.RateMeMode
import de.letzgo.stashy.ui.feeds.FeedMediaRequest
import de.letzgo.stashy.ui.feeds.FeedSegment
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File

/** Stasharr: a scene that is only a stretch of its file. */
class ScenePartsTest {
    private val part = ScenePart(600.0, 900.0)

    private fun raw(name: String) = File("../../graphql/$name.graphql").readText()
    private fun parts(document: String) = Regex("""\bpart \{ start end \}""").findAll(SceneParts.addTo(document)).count()

    @Test fun everySceneDocumentAsksForThePart() {
        for (name in listOf("fragment_SceneFields", "fragment_SceneListFields", "findScenesCompact", "findSceneMarkers", "sceneUpdate"))
            assertEquals(name, 1, parts(raw(name)))
    }

    @Test fun imagesAndGalleriesHaveNoPart() {
        for (name in listOf("fragment_ImageFields", "fragment_GalleryFields")) assertEquals(name, raw(name), SceneParts.addTo(raw(name)))
        val image = "{ findImage(id: 1) { paths { thumbnail preview image } } }"
        assertEquals(image, SceneParts.addTo(image))
    }

    @Test fun stubsGetTheirPartToo() {
        assertEquals("{ scene { id part { start end } paths { screenshot } } }", SceneParts.addTo("{ scene { id paths { screenshot } } }"))
    }

    @Test fun wholeFilesAreNotCut() {
        assertEquals(FileClip(0.0, 0.0, null), FileClip.of(null, 30.0, isProgressiveTranscode = false))
        assertEquals(FileClip(30.0, 0.0, null), FileClip.of(null, 30.0, isProgressiveTranscode = true))
        assertEquals(FileClip(0.0, 0.0, null), FileClip.of(ScenePart(5.0, 5.0), 0.0, isProgressiveTranscode = false))
    }

    @Test fun seekableSourcesAreCutOnBothSides() {
        assertEquals(FileClip(0.0, 600.0, 900.0), FileClip.of(part, 42.0, isProgressiveTranscode = false))
    }

    @Test fun transcodesStartInThePartAndStopInTime() {
        assertEquals(FileClip(642.0, 0.0, 258.0), FileClip.of(part, 42.0, isProgressiveTranscode = true))
        assertEquals(0.1, FileClip.of(part, 300.0, isProgressiveTranscode = true).clipEnd!!, 0.0)
    }

    @Test fun feedSegmentsCountFromThePart() {
        fun request(segment: FeedSegment?, part: ScenePart?) = FeedMediaRequest("1", listOf("u"), loop = true, segment = segment, part = part).clip
        assertNull(request(null, null))
        assertEquals(part, request(null, part))
        assertEquals(ScenePart(10.0, 20.0), request(FeedSegment(10.0, 20.0), null))
        assertEquals(ScenePart(610.0, 620.0), request(FeedSegment(10.0, 20.0), part))
    }

    @Test fun downloadsRememberThePart() {
        val scene = DownloadedScene(id = "1", localVideoPath = "1/video.mp4", part = part)
        assertEquals(part, DownloadsMetadataCodec.decodeScenes(DownloadsMetadataCodec.encodeScenes(listOf(scene))).single().part)
        assertFalse(DownloadsMetadataCodec.encodeScenes(listOf(scene.copy(part = null))).contains("part"))
    }

    // MARK: - Delete

    private class Steps(val answer: () -> Boolean = { true }) {
        val log = mutableListOf<String>()
        fun run(scene: Scene) = runBlocking {
            SceneDeletion.delete(scene, destroy = { log += it.toString(); answer() }, onDestroyed = { log += "gone $it" })
        }
    }
    private val scene = Scene(id = "1", files = listOf(SceneFile(id = "9")))

    @Test fun deletesSceneAndFileInOneRequest() {
        val steps = Steps()
        assertTrue(steps.run(scene))
        assertEquals(listOf("""{"input":{"id":"1","delete_file":true}}""", "gone 1"), steps.log)
    }

    @Test fun aRefusedDeleteIsNoSuccess() {
        for (answer in listOf<() -> Boolean>({ false }, { error("forbidden") })) {
            val steps = Steps(answer)
            assertFalse(steps.run(scene))
            assertEquals(1, steps.log.size)
        }
    }

    @Test fun theFileOfAPartStays() {
        val steps = Steps()
        assertTrue(steps.run(scene.copy(part = part)))
        assertEquals(listOf("""{"input":{"id":"1","delete_file":false}}""", "gone 1"), steps.log)
    }

    @Test fun theQuestionNamesFilesOnlyWhenTheyGo() {
        fun title(mode: RateMeMode, keeps: Boolean) = RateMeLogic.deleteConfirmationTitle(mode, keeps)
        assertEquals("Really delete scene and files?", title(RateMeMode.Scenes, false))
        assertEquals("Delete scene?", title(RateMeMode.Scenes, true))
        assertEquals("Really delete image?", title(RateMeMode.Images, true))
        assertFalse(RateMeLogic.deleteConfirmationMessage(RateMeMode.Scenes, "A", keepsFile = true).contains("files"))
    }

    @Test fun cancellingIsNotAFailedDelete() {
        val result = runCatching { runBlocking { SceneDeletion.delete(scene, destroy = { throw CancellationException() }, onDestroyed = {}) } }
        assertTrue(result.exceptionOrNull() is CancellationException)
    }
}
