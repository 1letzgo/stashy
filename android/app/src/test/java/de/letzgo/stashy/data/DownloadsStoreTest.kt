package de.letzgo.stashy.data

import de.letzgo.stashy.data.tools.DownloadHttpException
import de.letzgo.stashy.data.tools.DownloadsPendingStore
import de.letzgo.stashy.data.tools.DownloadsResume
import de.letzgo.stashy.data.tools.DownloadsRetry
import de.letzgo.stashy.data.tools.DownloadsStore
import de.letzgo.stashy.data.tools.DownloadsTransfer
import de.letzgo.stashy.data.tools.PendingImage
import de.letzgo.stashy.data.tools.PendingImageDownload
import kotlinx.coroutines.runBlocking
import okhttp3.OkHttpClient
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Test
import java.io.File
import java.net.InetAddress
import java.net.ServerSocket
import java.nio.file.Files

/** Downloads per server, their safety copy and the resume of a broken transfer. */
class DownloadsStoreTest {
    private lateinit var root: File
    private var server: ServerSocket? = null

    @Before fun setUp() { root = Files.createTempDirectory("downloads").toFile() }
    @After fun tearDown() { server?.close(); root.deleteRecursively() }

    private fun scene(id: String) = DownloadedScene(id = id, title = "Scene $id", localVideoPath = "$id/video.mp4", localThumbnailPath = "$id/thumbnail.jpg")
    private fun folder(dir: File, name: String, vararg files: String) =
        File(dir, name).apply { mkdirs(); files.forEach { File(this, it).writeText("data-$it") } }

    @Test fun oldDownloadsMoveToTheActiveServerOnce() {
        folder(root, "42", "video.mp4", "thumbnail.jpg")
        folder(root, "gallery-7", "1.jpg")
        File(root, Downloads.METADATA_FILE).writeText(DownloadsMetadataCodec.encodeScenes(listOf(scene("42"))))

        assertFalse("without a server nothing moves", DownloadsStore.migrateLegacy(root, DownloadsStore.NO_SERVER))
        assertTrue(File(root, "42").exists())

        assertTrue(DownloadsStore.migrateLegacy(root, "A"))
        assertEquals("data-video.mp4", File(root, "A/42/video.mp4").readText())
        assertTrue(File(root, "A/gallery-7/1.jpg").exists())
        assertEquals(listOf("42"), DownloadsStore.readScenes(File(root, "A")).orEmpty().map { it.id })
        assertEquals("A", DownloadsStore.legacyServerKey(root))

        assertFalse("only the first server gets them", DownloadsStore.migrateLegacy(root, "B"))
        assertFalse(File(root, "B").exists())
        assertTrue(DownloadsStore.readScenes(File(root, "B")) is DownloadsStore.Read.Missing)
    }

    @Test fun damagedListFallsBackToTheSafetyCopyAndDeletesNothing() {
        DownloadsStore.writeScenes(root, listOf(scene("1")))
        DownloadsStore.writeScenes(root, listOf(scene("1"), scene("2")))
        folder(root, "1", "video.mp4"); folder(root, "2", "video.mp4"); folder(root, "3", "video.mp4")
        File(root, Downloads.METADATA_FILE).writeText("[{\"id\":\"1\",")

        val read = DownloadsStore.readScenes(root)
        assertEquals(listOf("1"), read.orEmpty().map { it.id })
        assertTrue((read as DownloadsStore.Read.Ok).fromBackup)
        assertEquals(emptyList<String>(), DownloadsStore.cleanup(root, read, DownloadsStore.readGalleries(root), emptySet()))
        assertTrue(File(root, "2/video.mp4").exists())
        assertEquals(listOf("2", "3"), DownloadsStore.recoverScenes(root, setOf("1"), emptySet(), 5.0).map { it.id }.sorted())
        assertEquals("2/video.mp4", DownloadsStore.recoverScenes(root, setOf("1", "3"), emptySet(), 5.0).single().localVideoPath)

        // A save over the damaged file must not replace the good copy with the damaged text.
        DownloadsStore.writeScenes(root, listOf(scene("1"), scene("2"), scene("3")))
        assertEquals(3, DownloadsStore.readScenes(root).orEmpty().size)
        File(root, Downloads.METADATA_FILE).delete()
        assertEquals(listOf("1"), DownloadsStore.readScenes(root).orEmpty().map { it.id })
    }

    @Test fun bothListsDamagedMeansUnreadable() {
        File(root, Downloads.METADATA_FILE).writeText("broken")
        folder(root, "5", "video.mkv")
        val read = DownloadsStore.readScenes(root)
        assertTrue(read is DownloadsStore.Read.Unreadable)
        assertEquals(emptyList<String>(), DownloadsStore.cleanup(root, read, DownloadsStore.readGalleries(root), emptySet()))
        assertTrue(File(root, "5").exists())
    }

    @Test fun cleanupRemovesOnlyRealOrphans() {
        DownloadsStore.writeScenes(root, listOf(scene("1")))
        folder(root, "1", "video.mp4"); folder(root, "2", "video.mp4.part"); folder(root, "3", "video.mp4.part"); folder(root, "gallery-9", "1.jpg")
        val scenes = DownloadsStore.readScenes(root)
        assertEquals(listOf("2"), DownloadsStore.cleanup(root, scenes, DownloadsStore.readGalleries(root), setOf("3")))
        assertTrue("the gallery list is missing, so its folders stay", File(root, "gallery-9").exists())
        File(root, Downloads.GALLERY_METADATA_FILE).writeText("{")
        folder(root, "2", "video.mp4.part")
        assertEquals(emptyList<String>(), DownloadsStore.cleanup(root, scenes, DownloadsStore.readGalleries(root), emptySet()))
        DownloadsStore.writeGalleries(root, emptyList())
        assertEquals(listOf("2", "3", "gallery-9"), DownloadsStore.cleanup(root, scenes, DownloadsStore.readGalleries(root), emptySet()).sorted())
        assertTrue(File(root, "1/video.mp4").exists())
    }

    @Test fun partialVideoIsNotRecovered() {
        folder(root, "8", "video.mp4", "video.mp4.part")
        folder(root, "gallery-1", "video.mp4")
        assertEquals(emptyList<DownloadedScene>(), DownloadsStore.recoverScenes(root, emptySet(), emptySet(), 0.0))
    }

    @Test fun readdedServerFindsItsDownloads() {
        val old = folder(root, "OLD", "x"); DownloadsStore.rememberAddress(old, "stash.lan:9999")
        val saved = folder(root, "SAVED", "x"); DownloadsStore.rememberAddress(saved, "stash.lan:9999")
        assertFalse(DownloadsStore.adoptOrphan(root, "NEW", "other.lan:9999", setOf("SAVED", "NEW")))
        assertTrue(DownloadsStore.adoptOrphan(root, "NEW", "stash.lan:9999", setOf("SAVED", "NEW")))
        assertTrue(File(root, "NEW/x").exists())
        assertTrue("a saved server keeps its own", File(root, "SAVED/x").exists())
        assertFalse("a server with downloads takes nothing over", DownloadsStore.adoptOrphan(root, "NEW", "stash.lan:9999", setOf("NEW")))
    }

    @Test fun jobKeysCarryTheServer() {
        val a = DownloadsPendingStore.sceneKey("A-1", "42")
        assertFalse(a == DownloadsPendingStore.sceneKey("B-2", "42"))
        assertTrue(DownloadsPendingStore.isSceneKey(a))
        assertEquals("42", DownloadsPendingStore.idForKey(a))
        assertEquals("A-1", DownloadsPendingStore.serverKeyForKey(a))
        val entry = DownloadsPendingStore.entryKey("A-1", "image-9")
        assertFalse(DownloadsPendingStore.isSceneKey(entry))
        assertEquals("image-9", DownloadsPendingStore.idForKey(entry))
        assertEquals("42", DownloadsPendingStore.idForKey("scene-42"))
        assertEquals("tag-3", DownloadsPendingStore.idForKey("entry-tag-3"))
    }

    @Test fun apiKeyLeavesTheUrl() {
        assertEquals("http://x/scene/1/stream", DownloadsPendingStore.unsigned("http://x/scene/1/stream?apikey=abc"))
        assertEquals("http://x/i?t=1&w=2", DownloadsPendingStore.unsigned("http://x/i?t=1&ApiKey=a%20b&w=2"))
        assertEquals("http://x/i#f", DownloadsPendingStore.unsigned("http://x/i?apikey=1#f"))
        assertEquals("http://x/i", DownloadsPendingStore.unsigned("http://x/i"))
    }

    @Test fun imageBatches() {
        fun image(id: String) = DownloadedGalleryImage(id = id, localPath = "gallery-g/$id.jpg")
        fun job(mode: String, n: Int, count: Int?) = PendingImageDownload("g", "G", "G", mode, List(n) { PendingImage("$it", "u") }, serverImageCount = count)
        val partial = DownloadsImageCommit.merge(emptyList(), job(PendingImageDownload.MODE_NEW, 3, 3), listOf(image("1"), image("2")), 1.0)
        assertTrue("two of three is not complete", partial.single().mayHaveMore)
        val synced = DownloadsImageCommit.merge(partial, job(PendingImageDownload.MODE_SYNC, 1, 3), listOf(image("0"), image("1")), 2.0)
        assertEquals(listOf("0", "1", "2"), synced.single().images.map { it.id })
        assertFalse(synced.single().mayHaveMore)
        assertEquals(partial, DownloadsImageCommit.merge(partial, job(PendingImageDownload.MODE_NEW, 1, 3), emptyList(), 2.0))
    }

    @Test fun retryRules() {
        assertTrue(DownloadsRetry.shouldRetry(0, java.io.IOException("reset")))
        assertTrue(DownloadsRetry.shouldRetry(3, DownloadHttpException(503)))
        assertTrue(DownloadsRetry.shouldRetry(3, DownloadHttpException(429)))
        assertFalse(DownloadsRetry.shouldRetry(0, DownloadHttpException(404)))
        assertFalse(DownloadsRetry.shouldRetry(DownloadsRetry.MAX_ATTEMPTS - 1, java.io.IOException("reset")))
    }

    @Test fun resumeDecisions() {
        assertEquals(DownloadsResume.Action.Append, DownloadsResume.action(206, 100, "bytes 100-999/1000"))
        assertEquals(DownloadsResume.Action.Fail, DownloadsResume.action(206, 100, "bytes 0-999/1000"))
        assertEquals(DownloadsResume.Action.Restart, DownloadsResume.action(200, 100, null))
        assertEquals(DownloadsResume.Action.Complete, DownloadsResume.action(416, 1000, "bytes */1000"))
        assertEquals(DownloadsResume.Action.Restart, DownloadsResume.action(416, 1200, "bytes */1000"))
        assertEquals(DownloadsResume.Action.Fail, DownloadsResume.action(500, 0, null))
        assertNull(DownloadsResume.parseContentRange("items 1-2/3"))
    }

    // MARK: real HTTP

    private val payload = ByteArray(300_000) { (it % 251).toByte() }
    private val ranges = java.util.Collections.synchronizedList(mutableListOf<String?>())

    /** A tiny file server with ETag and Range; [cutAfter] breaks the answer off after that many bytes. */
    private fun serve(etag: () -> String, cutAfter: (Int) -> Int?): String {
        val socket = ServerSocket(0, 5, InetAddress.getByName("127.0.0.1")).also { server = it }
        kotlin.concurrent.thread(isDaemon = true) {
            var hits = 0
            while (!socket.isClosed) runCatching {
                socket.accept().use { client ->
                    val headers = client.getInputStream().bufferedReader().lineSequence().takeWhile { it.isNotEmpty() }.toList().drop(1)
                        .associate { it.substringBefore(':').lowercase() to it.substringAfter(':').trim() }
                    val range = headers["range"]; ranges += range
                    val from = if (range != null && headers["if-range"] == etag()) range.removePrefix("bytes=").removeSuffix("-").toInt() else 0
                    val head = buildString {
                        append(if (from > 0) "HTTP/1.1 206 Partial Content\r\n" else "HTTP/1.1 200 OK\r\n")
                        append("ETag: ${etag()}\r\nContent-Length: ${payload.size - from}\r\nConnection: close\r\n")
                        if (from > 0) append("Content-Range: bytes $from-${payload.size - 1}/${payload.size}\r\n")
                        append("\r\n")
                    }
                    val left = payload.size - from
                    val out = client.getOutputStream()
                    out.write(head.toByteArray())
                    out.write(payload, from, cutAfter(hits++)?.coerceAtMost(left) ?: left)
                    out.flush()
                }
            }
        }
        return "http://127.0.0.1:${socket.localPort}/video"
    }

    private fun fetch(url: String, target: File) = runBlocking { DownloadsTransfer.transfer(OkHttpClient(), url, target, null) { _, _ -> } }

    @Test fun brokenTransferContinuesWhereItStopped() {
        val url = serve({ "\"v1\"" }) { hit -> if (hit == 0) 100_000 else null }
        val target = File(root, "1/video.mp4")
        try { fetch(url, target); fail("the first run breaks off") } catch (_: java.io.IOException) {}
        assertFalse("unfinished is never visible as finished", target.exists())
        val have = File(target.path + ".part").length()
        assertTrue("$have", have in 1..100_000)
        fetch(url, target)
        assertArrayEquals(payload, target.readBytes())
        assertEquals("bytes=$have-", ranges.last())
        assertEquals(listOf("video.mp4"), target.parentFile!!.list()!!.toList())
    }

    @Test fun changedFileStartsOver() {
        var tag = "\"v1\""
        val url = serve({ tag }) { hit -> if (hit == 0) 100_000 else null }
        val target = File(root, "1/video.mp4")
        runCatching { fetch(url, target) }
        tag = "\"v2\""
        fetch(url, target)
        assertArrayEquals(payload, target.readBytes())
    }

    @Test fun redirectSecrets() {
        assertEquals(emptySet<String>(), RedirectSecrets.toRemove("a", "a", false, setOf("ApiKey"), emptyList()))
        assertEquals(emptySet<String>(), RedirectSecrets.toRemove("a", "b", true, setOf("ApiKey"), emptyList()))
        val removed = RedirectSecrets.toRemove("a", "b", false, setOf("Range", "X-Token"), listOf("CF-Access"))
        assertTrue(removed.containsAll(listOf("ApiKey", "X-Token", "CF-Access")))
        assertFalse("Range" in removed)
    }
}
