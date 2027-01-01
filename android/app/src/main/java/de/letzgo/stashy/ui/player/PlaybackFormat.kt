package de.letzgo.stashy.ui.player

import java.util.Locale
import kotlin.math.roundToLong

/** Pure formatting helpers of the player (iOS: `AetherTimeBar.formatTime`, `widestLabel`, `speedLabel`). */
object PlaybackFormat {
    /** iOS: `AetherTimeBar.formatTime` — `h:mm:ss` from an hour on, else `m:ss`; invalid → `0:00`. */
    fun time(seconds: Double): String {
        if (!seconds.isFinite() || seconds < 0) return "0:00"
        val total = seconds.toLong()
        val h = total / 3600; val m = (total % 3600) / 60; val s = total % 60
        return if (h > 0) String.format(Locale.US, "%d:%02d:%02d", h, m, s) else String.format(Locale.US, "%d:%02d", m, s)
    }

    /** iOS: `AetherTimeBar.widestLabel(for:)` — the widest string [time] can produce for this duration. */
    fun widestLabel(duration: Double): String = when {
        duration >= 36000 -> "00:00:00"
        duration >= 3600 -> "0:00:00"
        duration >= 600 -> "00:00"
        else -> "0:00"
    }

    /** iOS: `AetherSceneSurface.speedLabel` — `1×`, `0.75×`, `1.5×`. */
    fun speedLabel(rate: Float): String {
        val rounded = (rate * 100).roundToLong() / 100.0
        val text = if (rounded == Math.rint(rounded)) rounded.toLong().toString()
        else rounded.toBigDecimal().stripTrailingZeros().toPlainString()
        return "$text×"
    }

    /**
     * iOS: `MarkerTrimModel.timeText` — the marker sheet's times, with and without Custom:
     * `1:05.120`, `h:mm:ss.mmm` from an hour on; cut (not rounded) to the millisecond.
     */
    fun exactTime(seconds: Double): String {
        val ms = if (seconds.isFinite() && seconds > 0) Math.floor(seconds * 1000 + 1e-3).toLong() else 0L
        return time((ms / 1000).toDouble()) + String.format(Locale.US, ".%03d", ms % 1000)
    }

    /** iOS: `AddMarkerSheet.parseTime` — plain seconds, `MM:SS` or `HH:MM:SS`; empty / zero → null. */
    fun parseTime(text: String): Double? {
        if (text.isEmpty()) return null
        // The number pad offers a comma too.
        val typed = text.replace(',', '.')
        typed.toDoubleOrNull()?.let { return it }
        val parts = typed.split(":").mapNotNull { it.trim().toDoubleOrNull() }.reversed()
        var total = 0.0; var multiplier = 1.0
        for (p in parts) { total += p * multiplier; multiplier *= 60 }
        return if (total > 0) total else null
    }

    /** iOS: `VideoResolutionLabel.text` — Stash's own steps, decided by the shorter side (cover, player menu, TV scene page). */
    fun resolutionLabel(width: Int?, height: Int?): String? {
        val h = height?.takeIf { it > 0 } ?: return null
        val side = width?.takeIf { it > 0 }?.let { minOf(it, h) } ?: h
        return when {
            side >= 6144 -> "8K+"
            side >= 3840 -> "8K"
            side >= 3584 -> "7K"
            side >= 3000 -> "6K"
            side >= 2560 -> "5K"
            side >= 1920 -> "4K"
            side >= 1440 -> "1440p"
            side >= 1080 -> "1080p"
            side >= 720 -> "720p"
            else -> "${side}p"
        }
    }
}
