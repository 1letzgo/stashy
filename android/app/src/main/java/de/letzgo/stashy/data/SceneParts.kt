package de.letzgo.stashy.data

import kotlinx.serialization.Serializable
import java.util.concurrent.ConcurrentHashMap

/**
 * Stasharr: the scene is this stretch of its file, in seconds of the file (iOS: `ScenePart`).
 * Everything else the server says about the scene — duration, resume time, markers, sprites,
 * preview — counts from the start of the part. Only the streams deliver the whole file, so the
 * players cut them ([FileClip]).
 */
@Serializable
data class ScenePart(val start: Double = 0.0, val end: Double = 0.0) {
    val length: Double get() = end - start
    val isValid: Boolean get() = start >= 0 && end > start
}

/** The stretch of the file [this] scene plays; null = the whole file. Downloads remember theirs for offline use. */
val Scene.filePart: ScenePart? get() = (part ?: Downloads.downloadedScene(id)?.part)?.takeIf { it.isValid }

/** What a player asks for and cuts away: the URL's `?start=` (transcode only) and the clip in the delivered stream. */
data class FileClip(val urlStart: Double, val clipStart: Double, val clipEnd: Double?) {
    companion object {
        /**
         * [part] of a file played from [startAt] (time of the part). Originals, downloads and HLS
         * deliver the whole file: cut on both sides. The progressive transcode cannot be seeked;
         * the server starts it at `?start=` and the player only has to stop in time.
         */
        fun of(part: ScenePart?, startAt: Double, isProgressiveTranscode: Boolean): FileClip {
            val p = part?.takeIf { it.isValid }
            if (!isProgressiveTranscode) return FileClip(0.0, p?.start ?: 0.0, p?.end)
            val urlStart = (p?.start ?: 0.0) + startAt
            // Never an empty clip, also when the start lies at the very end.
            return FileClip(urlStart, 0.0, p?.let { maxOf(0.1, it.end - urlStart) })
        }
    }
}

object SceneParts {
    private val cache = ConcurrentHashMap<String, String>()
    /**
     * Only scenes have a `stream` or `screenshot` inside `paths`. The screenshot alone counts too:
     * such a scene can still be played, its stream address follows from the id.
     */
    private val scenePaths = Regex("""\bpaths\s*\{[^{}]*\b(?:stream|screenshot)\b[^{}]*\}""")

    /** [document] asking for `part` wherever it asks for a scene's paths. Older servers refuse the field. */
    fun addTo(document: String): String = cache.getOrPut(document) {
        scenePaths.replace(document) { "part { start end } " + it.value }
    }
}
