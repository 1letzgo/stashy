package de.letzgo.stashy.data.tools

import de.letzgo.stashy.data.DownloadedGallery
import de.letzgo.stashy.data.DownloadedScene
import de.letzgo.stashy.data.Downloads
import de.letzgo.stashy.data.DownloadsMetadataCodec
import java.io.File
import java.io.FileOutputStream

/**
 * File layout and metadata files of the offline store. Pure `java.io` (unit-tested).
 *
 * iOS: the store half of `DownloadManager` (StashDBViewModel.swift): `Downloads/<serverID>/…`,
 * because every Stash server counts its ids from 1. Android adds a `.bak` copy of each metadata
 * file and never cleans up folders while a metadata file is unreadable.
 */
internal object DownloadsStore {
    /** iOS: `perServerMarker`. On Android it holds the server key that got the old downloads. */
    const val PER_SERVER_MARKER = ".per-server"
    /** iOS: `activeServerKey()` without a server. */
    const val NO_SERVER = "no-server"
    /** Address of the server a tree belongs to, so re-adding a deleted server finds its files again. */
    const val ADDRESS_FILE = ".server-address"
    private const val BACKUP = ".bak"

    /** Folder name of a server id; ids are UUIDs, everything unsafe in a path is replaced. */
    fun serverKey(id: String?): String =
        id?.takeIf { it.isNotBlank() }?.replace(Regex("[^A-Za-z0-9-]"), "-") ?: NO_SERVER

    /** Outcome of reading one metadata file. */
    sealed class Read<out T> {
        /** Neither the file nor its backup exists. */
        data object Missing : Read<Nothing>()
        /** [fromBackup]: the main file was damaged or gone, the previous version was used. */
        data class Ok<T>(val list: List<T>, val fromBackup: Boolean) : Read<T>()
        /** Something is there but cannot be read: nothing may be deleted on this basis. */
        data object Unreadable : Read<Nothing>()

        fun orEmpty(): List<T> = (this as? Ok)?.list.orEmpty()
    }

    fun readScenes(dir: File): Read<DownloadedScene> =
        read(File(dir, Downloads.METADATA_FILE), DownloadsMetadataCodec::decodeScenes)

    fun readGalleries(dir: File): Read<DownloadedGallery> =
        read(File(dir, Downloads.GALLERY_METADATA_FILE), DownloadsMetadataCodec::decodeGalleries)

    fun <T> read(file: File, decode: (String) -> List<T>): Read<T> {
        val backup = File(file.path + BACKUP)
        if (file.exists()) {
            runCatching { decode(file.readText()) }.getOrNull()?.let { return Read.Ok(it, fromBackup = false) }
            // Keep the damaged text for diagnosis; the next save writes a good file.
            runCatching { file.copyTo(File(file.path + ".unreadable"), overwrite = true) }
        }
        if (backup.exists()) {
            runCatching { decode(backup.readText()) }.getOrNull()?.let { return Read.Ok(it, fromBackup = true) }
        }
        return if (file.exists() || backup.exists()) Read.Unreadable else Read.Missing
    }

    /**
     * Writes [text] so that a readable version exists at every moment: temp file, fsync, the current
     * file becomes `.bak` (only while [isReadable]), then rename.
     */
    fun write(file: File, text: String, isReadable: (String) -> Boolean): Boolean = runCatching {
        file.parentFile?.mkdirs()
        val tmp = File(file.path + ".tmp")
        FileOutputStream(tmp).use { out ->
            out.write(text.toByteArray())
            out.flush()
            runCatching { out.fd.sync() }
        }
        if (file.exists() && runCatching { isReadable(file.readText()) }.getOrDefault(false)) {
            val backupTmp = File(file.path + "$BACKUP.tmp")
            file.copyTo(backupTmp, overwrite = true)
            backupTmp.renameTo(File(file.path + BACKUP))
        }
        // rename(2) replaces the target atomically.
        tmp.renameTo(file) || (file.delete() && tmp.renameTo(file))
    }.getOrDefault(false)

    fun writeScenes(dir: File, list: List<DownloadedScene>) =
        write(File(dir, Downloads.METADATA_FILE), DownloadsMetadataCodec.encodeScenes(list)) { DownloadsMetadataCodec.decodeScenes(it); true }

    fun writeGalleries(dir: File, list: List<DownloadedGallery>) =
        write(File(dir, Downloads.GALLERY_METADATA_FILE), DownloadsMetadataCodec.encodeGalleries(list)) { DownloadsMetadataCodec.decodeGalleries(it); true }

    /**
     * iOS: `migrateLegacyStoreIfNeeded` — downloads made before the per-server layout lie directly
     * in `Downloads/` and go to the server active on the first launch with a server. Files are only
     * moved, never overwritten; an item that could not be moved keeps the marker away, so the next
     * launch tries again.
     */
    fun migrateLegacy(root: File, serverKey: String): Boolean {
        val marker = File(root, PER_SERVER_MARKER)
        if (serverKey == NO_SERVER || marker.exists()) return false
        val target = File(root, serverKey).apply { mkdirs() }
        var complete = true
        root.listFiles().orEmpty().forEach { item ->
            if (item.name == serverKey || item.name == NO_SERVER || item.name == PER_SERVER_MARKER) return@forEach
            // Another server's tree (a run before could not move everything).
            if (File(item, ADDRESS_FILE).exists()) return@forEach
            val destination = File(target, item.name)
            if (destination.exists()) return@forEach
            if (!item.renameTo(destination)) complete = false
        }
        if (complete) marker.writeText(serverKey)
        return true
    }

    /** The server that got the pre-split downloads; pending jobs without a server belong to it. */
    fun legacyServerKey(root: File): String? =
        runCatching { File(root, PER_SERVER_MARKER).readText().trim() }.getOrNull()?.takeIf { it.isNotEmpty() }

    /**
     * A server that was deleted and added again has a new id. When it has no tree yet, the tree of a
     * no longer saved server with the same address becomes its own.
     */
    fun adoptOrphan(root: File, serverKey: String, address: String, savedKeys: Set<String>): Boolean {
        if (serverKey == NO_SERVER || address.isBlank()) return false
        val own = File(root, serverKey)
        if (own.list().orEmpty().any { it != ADDRESS_FILE }) return false
        val orphan = root.listFiles().orEmpty().firstOrNull { dir ->
            dir.isDirectory && dir.name != NO_SERVER && dir.name !in savedKeys && dir.name != serverKey &&
                runCatching { File(dir, ADDRESS_FILE).readText().trim() }.getOrNull().equals(address, ignoreCase = true)
        } ?: return false
        own.deleteRecursively()
        return orphan.renameTo(own)
    }

    fun rememberAddress(dir: File, address: String) {
        val file = File(dir, ADDRESS_FILE)
        if (runCatching { file.readText() }.getOrNull() != address) runCatching { file.writeText(address) }
    }

    /**
     * iOS: `cleanupIncompleteDownloads` — folders without metadata and without a pending job go.
     * Only when the scene list was read and the gallery list is not damaged: with an unreadable
     * list a folder cannot be told from an orphan.
     */
    fun cleanup(dir: File, scenes: Read<DownloadedScene>, galleries: Read<DownloadedGallery>, protected: Set<String>): List<String> {
        if (scenes !is Read.Ok || scenes.fromBackup) return emptyList()
        if (galleries is Read.Unreadable || (galleries is Read.Ok && galleries.fromBackup)) return emptyList()
        val keep = protected + scenes.list.map { it.id } + galleries.orEmpty().map { Downloads.galleryFolderName(it.id) }
        // A lost gallery file must not cost the images: only scene folders can be orphans then.
        val orphans = dir.listFiles().orEmpty().filter {
            it.isDirectory && it.name !in keep && !(galleries is Read.Missing && it.name.startsWith("gallery-"))
        }
        return orphans.filter { it.deleteRecursively() }.map { it.name }
    }

    /**
     * Scene folders with a finished video that no list names, used when the scene list is damaged or
     * lost together with its backup: the files come back under their id instead of vanishing.
     */
    fun recoverScenes(dir: File, known: Set<String>, protected: Set<String>, now: Double): List<DownloadedScene> =
        dir.listFiles().orEmpty()
            .filter { it.isDirectory && it.name !in known && it.name !in protected && it.name.all(Char::isDigit) }
            .mapNotNull { folder ->
                val files = folder.listFiles().orEmpty()
                if (files.any { it.name.endsWith(".part") }) return@mapNotNull null
                val video = files.firstOrNull { it.isFile && it.nameWithoutExtension == "video" && it.length() > 0 } ?: return@mapNotNull null
                DownloadedScene(
                    id = folder.name, title = null, downloadDate = now,
                    localVideoPath = "${folder.name}/${video.name}", localThumbnailPath = "${folder.name}/thumbnail.jpg",
                )
            }
}

/** What a failed transfer means for its job. Pure (unit-tested). */
internal object DownloadsRetry {
    /** Runs of one job before it is given up (backoff 15 s, 30 s, 1 min … about half an hour). */
    const val MAX_ATTEMPTS = 8

    /** 4xx answers do not get better by asking again, except timeout and rate limit. */
    fun isPermanent(error: Throwable): Boolean {
        val code = (error as? DownloadHttpException)?.code ?: return false
        return code in 400..499 && code != 408 && code != 425 && code != 429
    }

    fun shouldRetry(attempt: Int, error: Throwable): Boolean = !isPermanent(error) && attempt + 1 < MAX_ATTEMPTS
}

class DownloadHttpException(val code: Int) : java.io.IOException("HTTP $code")

/** Resume bookkeeping of a `.part` file. Pure (unit-tested). */
internal object DownloadsResume {
    enum class Action { Append, Restart, Complete, Fail }

    /** `Content-Range: bytes 100-999/1000` → (100, 1000); total null when unknown. */
    fun parseContentRange(value: String?): Pair<Long?, Long?>? {
        val m = Regex("""^bytes\s+(?:(\d+)-\d+|\*)/(\d+|\*)$""", RegexOption.IGNORE_CASE).matchEntire(value?.trim() ?: return null) ?: return null
        return m.groupValues[1].toLongOrNull() to m.groupValues[2].toLongOrNull()
    }

    /** What to do with [partSize] bytes on disk after the server answered [code]. */
    fun action(code: Int, partSize: Long, contentRange: String?): Action {
        val range = parseContentRange(contentRange)
        return when {
            code == 206 && partSize > 0 && range?.first == partSize -> Action.Append
            // 200: the server ignored the range or the file changed (If-Range): start over.
            code == 200 -> Action.Restart
            code == 416 && partSize > 0 && range?.second == partSize -> Action.Complete
            code == 416 -> Action.Restart
            else -> Action.Fail
        }
    }
}
