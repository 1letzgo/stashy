package de.letzgo.stashy.ui.player

import androidx.compose.foundation.Image
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChanged
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import de.letzgo.stashy.ui.stashyGlass
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** iOS: `FeedSwipeScrub` — a sideways swipe over the picture seeks, in the scene player and in Feeds. */
object SwipeScrub {
    /** A swipe across the whole width moves at most this far; shorter videos move by their length. */
    const val LONGEST_SPAN = 150.0

    /** Clearly sideways only: paging and scrolling keep everything else. */
    fun isSideways(x: Float, y: Float): Boolean = abs(x) > abs(y) * 2

    /** Where a swipe of [distance] on a [width] wide picture leads; stops just short of the end. */
    fun target(start: Double, distance: Float, width: Float, duration: Double): Double {
        if (width <= 0 || !duration.isFinite() || duration <= 0) return max(0.0, start)
        val last = duration - min(0.5, duration * 0.05)
        val moved = distance.toDouble() / width * min(duration, LONGEST_SPAN)
        return min(max(0.0, start + moved), last)
    }

    /** "+0:30" / "-0:30". */
    fun deltaLabel(start: Double, target: Double): String =
        (if (target < start) "-" else "+") + PlaybackFormat.time(abs(target - start))
}

/** Position and length when a swipe begins. */
data class SwipeScrubStart(val seconds: Double, val duration: Double)

/**
 * One-finger sideways swipe. Runs in the Initial pass and consumes once it has decided for the
 * swipe, so taps, the hold and the page's scroll are cancelled; any other drag is left alone.
 *
 * [onBegin] answers null when no swipe may start now. [onEnd] gets null when the gesture was torn
 * down instead of finished (the view left the screen).
 */
fun Modifier.swipeScrubGestures(
    key: Any?,
    onBegin: () -> SwipeScrubStart?,
    onMove: (start: Double, target: Double) -> Unit,
    onEnd: (target: Double?) -> Unit,
): Modifier = composed {
    val begin by rememberUpdatedState(onBegin)
    val move by rememberUpdatedState(onMove)
    val end by rememberUpdatedState(onEnd)
    pointerInput(key) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false, pass = PointerEventPass.Initial)
            var start: SwipeScrubStart? = null
            var origin = Offset.Zero
            var target = 0.0
            var finished = false
            try {
                while (true) {
                    val event = awaitPointerEvent(PointerEventPass.Initial)
                    val change = event.changes.firstOrNull { it.id == down.id }
                    // A second finger is a pinch: the swipe ends where it is.
                    if (change == null || !change.pressed || event.changes.count { it.pressed } > 1) {
                        if (start != null) change?.consume()
                        break
                    }
                    val running = start
                    if (running == null) {
                        val moved = change.position - down.position
                        if (moved.getDistance() <= viewConfiguration.touchSlop) continue
                        if (!SwipeScrub.isSideways(moved.x, moved.y)) break
                        val begun = begin() ?: break
                        start = begun
                        origin = change.position
                        target = begun.seconds
                        change.consume()
                        move(begun.seconds, target)
                    } else {
                        if (change.positionChanged()) {
                            target = SwipeScrub.target(running.seconds, change.position.x - origin.x, size.width.toFloat(), running.duration)
                            move(running.seconds, target)
                        }
                        change.consume()
                    }
                }
                finished = true
            } finally {
                if (start != null) end(if (finished) target else null)
            }
        }
    }
}

/** iOS: `SwipeScrubBadge` — target time and distance, with a still while the time bar is hidden. */
@Composable
fun SwipeScrubBadge(start: Double, target: Double, modifier: Modifier = Modifier, image: ImageBitmap? = null) {
    Column(
        modifier.stashyGlass(RoundedCornerShape(24.dp)).padding(horizontal = 22.dp, vertical = 10.dp),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(2.dp),
    ) {
        if (image != null && image.width > 0 && image.height > 0) {
            // 180 dp on the longer side, whatever size the sprite tile has.
            val ratio = image.width.toFloat() / image.height
            Image(
                image, null,
                Modifier.padding(vertical = 4.dp).then(if (ratio >= 1f) Modifier.width(180.dp) else Modifier.height(180.dp))
                    .aspectRatio(ratio, matchHeightConstraintsFirst = ratio < 1f).clip(RoundedCornerShape(8.dp)),
            )
        }
        Text(PlaybackFormat.time(target), color = Color.White, style = TextStyle(fontSize = 20.sp, fontWeight = FontWeight.Bold, fontFeatureSettings = "tnum"))
        Text(SwipeScrub.deltaLabel(start, target), color = Color.White.copy(alpha = 0.75f), style = TextStyle(fontSize = 14.sp, fontFeatureSettings = "tnum"))
    }
}
