package de.letzgo.stashy.data

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/**
 * Settings › Playback › "Stream Source" (iOS `PlaybackSourceMode`, same key and raw values).
 * iOS "Automatic" also starts fragmented MP4s on HLS; Media3 plays those natively, so here
 * Automatic and Direct both start on the original.
 */
enum class StreamSourceMode(val raw: String) {
    Automatic("automatic"), Direct("direct"), Hls("hls");

    val label: String get() = tr(
        when (this) {
            Automatic -> R.string.automatic
            Direct -> R.string.playback_source_direct
            Hls -> R.string.playback_source_hls
        }
    )

    companion object {
        const val KEY = "player_source_mode"
        fun from(raw: String?) = entries.firstOrNull { it.raw == raw } ?: Automatic
    }
}

/**
 * Settings › Playback › "Streaming Quality" (#28): the size the server converts to. [resolution]
 * is Stash's `StreamingResolutionEnum`, sent as `resolution=`; [Original] sends none.
 */
enum class StreamQuality(val raw: String, val resolution: String?) {
    Original("original", null),
    P1080("1080p", "FULL_HD"),
    P720("720p", "STANDARD_HD"),
    P480("480p", "STANDARD"),
    P240("240p", "LOW");

    val label: String get() = if (this == Original) tr(R.string.original) else raw

    companion object {
        const val KEY = "player_stream_quality"
        fun from(raw: String?) = entries.firstOrNull { it.raw == raw } ?: Original
    }
}

/** What the player menu offers for the running video. */
enum class StreamChoice(val mode: StreamSourceMode, val quality: StreamQuality) {
    Original(StreamSourceMode.Direct, StreamQuality.Original),
    /** Converted at the server's own streaming size. */
    Hls(StreamSourceMode.Hls, StreamQuality.Original),
    P1080(StreamSourceMode.Hls, StreamQuality.P1080),
    P720(StreamSourceMode.Hls, StreamQuality.P720),
    P480(StreamSourceMode.Hls, StreamQuality.P480),
    P240(StreamSourceMode.Hls, StreamQuality.P240);

    val label: String get() = if (this == Hls) "HLS" else quality.label

    companion object {
        fun of(isTranscode: Boolean, quality: StreamQuality): StreamChoice =
            if (!isTranscode) Original else entries.first { it != Original && it.quality == quality }
    }
}

/** Where a video with a transcode ladder starts (iOS `PlaybackSourcePlan`). Pure logic. */
object StreamSourcePlan {
    fun isHls(url: String): Boolean = url.substringBefore('?').endsWith(".m3u8", ignoreCase = true)

    /**
     * -1 is the original, 0… an index into [fallbacks]. Without an HLS rung (downloads, previews,
     * clips) the original always plays.
     */
    fun startRung(mode: StreamSourceMode, quality: StreamQuality, fallbacks: List<String>): Int =
        if (mode == StreamSourceMode.Hls || quality != StreamQuality.Original) fallbacks.indexOfFirst(::isHls) else -1

    /** [url] with the `resolution` of [quality]; every other query item (the API key) is kept. */
    fun withQuality(url: String, quality: StreamQuality): String {
        val parsed = url.toHttpUrlOrNull() ?: return url
        if (quality.resolution == null && parsed.queryParameter("resolution") == null) return url
        return parsed.newBuilder().removeAllQueryParameters("resolution")
            .apply { quality.resolution?.let { addQueryParameter("resolution", it) } }
            .build().toString()
    }

    /** The sources a Feeds row tries in order: the original (unless a transcode is chosen), then the ladder. */
    fun sources(original: String?, fallbacks: List<String>, mode: StreamSourceMode, quality: StreamQuality): List<String> {
        val ladder = fallbacks.map { withQuality(it, quality) }
        val rung = startRung(mode, quality, ladder)
        return (if (rung < 0) listOfNotNull(original) + ladder else ladder.drop(rung)).distinct()
    }
}
