package de.letzgo.stashy.ui.scene

import kotlin.math.abs
import kotlin.math.floor

/** Start and end of a marker in the "Custom" editor, in scene seconds; the end is always after the start. */
data class MarkerCut(val start: Double, val end: Double) {
    val length: Double get() = end - start
}

/** What the frame buttons move: a handle, or the playhead after a tap on the timeline or a pause. */
enum class MarkerCutTarget { Start, End, Playhead }

/** The part of the video the timeline shows, in scene seconds. */
data class MarkerCutWindow(val from: Double, val length: Double) {
    val to: Double get() = from + length
    /** 0…1 inside the window, beyond it outside. */
    fun fraction(seconds: Double): Float = if (length > 0) ((seconds - from) / length).toFloat() else 0f
}

/**
 * The rules of the marker editor, without player or UI. A `duration` of 0 or less means unknown:
 * then only the start of the video limits the times.
 */
object MarkerCutMath {
    const val DEFAULT_LENGTH = 30.0
    const val WINDOW_BEFORE = 60.0
    const val WINDOW_AFTER = 120.0
    private const val FALLBACK_FPS = 30.0

    /** Length of one frame in seconds. */
    fun frameLength(fps: Double?): Double = 1.0 / (fps?.takeIf { it.isFinite() && it in 1.0..1000.0 } ?: FALLBACK_FPS)

    private fun limit(duration: Double) = if (duration > 0) duration else Double.MAX_VALUE

    /** Opens the editor: a missing or impossible end becomes start + 30 s, as far as the video goes. */
    fun initial(start: Double, end: Double?, duration: Double, frame: Double): MarkerCut {
        val max = limit(duration)
        val s = start.coerceIn(0.0, maxOf(0.0, max - frame))
        val e = (end?.takeIf { it > s } ?: (s + DEFAULT_LENGTH)).coerceIn(s + frame, maxOf(s + frame, max))
        return MarkerCut(s, e)
    }

    /** A handle dragged or stepped: it stops one frame before the other one. */
    fun moveStart(cut: MarkerCut, to: Double, frame: Double): MarkerCut =
        cut.copy(start = to.coerceIn(0.0, maxOf(0.0, cut.end - frame)))

    fun moveEnd(cut: MarkerCut, to: Double, duration: Double, frame: Double): MarkerCut {
        val min = cut.start + frame
        return cut.copy(end = to.coerceIn(min, maxOf(min, limit(duration))))
    }

    /** "Start Here": past the end the whole selection moves along, keeping its length where it fits. */
    fun startHere(cut: MarkerCut, at: Double, duration: Double, frame: Double): MarkerCut {
        if (at <= cut.end - frame) return moveStart(cut, at, frame)
        val max = limit(duration)
        val s = at.coerceIn(0.0, maxOf(0.0, max - frame))
        return MarkerCut(s, (s + cut.length).coerceIn(s + frame, maxOf(s + frame, max)))
    }

    /** "End Here": before the start the whole selection moves along, keeping its length where it fits. */
    fun endHere(cut: MarkerCut, at: Double, duration: Double, frame: Double): MarkerCut {
        if (at >= cut.start + frame) return moveEnd(cut, at, duration, frame)
        val e = maxOf(frame, at)
        return MarkerCut(maxOf(0.0, minOf(e - frame, e - cut.length)), e)
    }

    /** One minute before the start to two minutes after it; longer when the selection needs it. */
    fun window(cut: MarkerCut, duration: Double): MarkerCutWindow {
        val wanted = maxOf(WINDOW_BEFORE + WINDOW_AFTER, cut.length + 2 * WINDOW_BEFORE)
        val length = minOf(wanted, limit(duration))
        return pan(MarkerCutWindow(cut.start - WINDOW_BEFORE, length), 0.0, duration)
    }

    /** Moves the window by [by] seconds, staying inside the video. */
    fun pan(window: MarkerCutWindow, by: Double, duration: Double): MarkerCutWindow =
        window.copy(from = (window.from + by).coerceIn(0.0, maxOf(0.0, limit(duration) - window.length)))

    /** The least pan that brings [seconds] into view. */
    fun reveal(window: MarkerCutWindow, seconds: Double, duration: Double): MarkerCutWindow = when {
        seconds < window.from -> pan(window, seconds - window.from - window.length * 0.1, duration)
        seconds > window.to -> pan(window, seconds - window.to + window.length * 0.1, duration)
        else -> window
    }

    /**
     * Where to seek for the next (+1) or previous (-1) frame. The player shows the first frame at
     * or after the position, so it aims half a frame before the wanted one. [shown] is the exact
     * time of the picture on screen, null while a seek is still running ([aimed] is its target).
     */
    fun step(shown: Double?, aimed: Double, direction: Int, frame: Double): Double =
        maxOf(0.0, if (shown != null) shown + (direction - 0.5) * frame else aimed + direction * frame)

    /**
     * Whether a frame at [frameTime] answers the seek to [target]: the first one at or after it.
     * Variable frame rates get some room; a frame of an older seek further away does not count.
     */
    fun answers(target: Double, frameTime: Double, frame: Double): Boolean =
        frameTime >= target - 0.002 && frameTime <= target + maxOf(3 * frame, 0.25)

    /** Cut, not rounded, to the millisecond: rounding up would name the frame after the shown one. */
    fun toMillis(seconds: Double): Double = floor(seconds * 1000 + 1e-3) / 1000.0

    /** The frame a paused or playing main video shows at [position] started up to one frame earlier. */
    fun seekForShownFrame(position: Double, frame: Double): Double = maxOf(0.0, position - frame * 0.98)

    /** The handle under a touch at [x], null for the bare timeline. Close handles share the space between them. */
    fun handleAt(x: Float, startX: Float, endX: Float, reach: Float): MarkerCutTarget? {
        val inner = minOf(reach, (endX - startX) / 2f)
        return when {
            x >= startX - reach && x <= startX + inner -> MarkerCutTarget.Start
            x <= endX + reach && x >= endX - inner -> MarkerCutTarget.End
            else -> null
        }
    }

    /** Whether the times differ enough to matter to the server. */
    fun sameTime(a: Double?, b: Double?): Boolean = if (a == null || b == null) a == b else abs(a - b) < 0.0005

    /** A marker named after its old tag follows the new one; a title of its own stays. */
    fun editedTitle(title: String?, oldTagName: String?, newTagName: String): String =
        title?.takeIf { it.isNotBlank() && it != oldTagName } ?: newTagName
}
