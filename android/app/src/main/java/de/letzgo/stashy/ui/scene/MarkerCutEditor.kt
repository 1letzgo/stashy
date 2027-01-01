package de.letzgo.stashy.ui.scene

import de.letzgo.stashy.data.filePart
import android.graphics.Bitmap
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitHorizontalTouchSlopOrCancellation
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableDoubleStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.clipRect
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.positionChange
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.IntSize
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import de.letzgo.stashy.R
import de.letzgo.stashy.data.Prefs
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.IosTypography
import de.letzgo.stashy.ui.NativeTonalButton
import de.letzgo.stashy.ui.NativeType
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.nativeAccent
import de.letzgo.stashy.ui.player.MiniPlayerStore
import de.letzgo.stashy.ui.player.PlaybackFormat
import de.letzgo.stashy.ui.player.PlayerIcons
import de.letzgo.stashy.ui.player.PlayerMute
import de.letzgo.stashy.ui.player.SceneScrubSprites
import de.letzgo.stashy.ui.player.SourceKind
import de.letzgo.stashy.ui.player.StashPlayer
import de.letzgo.stashy.ui.player.VideoSurface
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.floor

/**
 * The second player of the marker sheet's "Custom" mode: which picture it shows, the selection and
 * the timeline's window. Made for one opened editor; [run] drives it and [release] ends it.
 *
 * [snapsFirstFrame]: a new marker starts on the frame the main video showed; an existing one keeps
 * its stored times until they are changed.
 */
internal class MarkerCutState(scene: Scene, start: Double, end: Double?, private val snapsFirstFrame: Boolean) {
    enum class Playing { Off, Free, Selection }

    val frame = MarkerCutMath.frameLength(scene.files?.firstOrNull()?.frameRate)
    private val declaredDuration = scene.sceneDuration ?: 0.0
    val player = StashPlayer(Prefs.appContext, StashPlayer.Role.Main)

    val duration: Double get() = declaredDuration.takeIf { it > 0 } ?: player.duration
    var cut by mutableStateOf(MarkerCutMath.initial(start, end, declaredDuration, frame)); private set
    var window by mutableStateOf(MarkerCutMath.window(cut, declaredDuration)); private set
    var target by mutableStateOf(MarkerCutTarget.Start); private set
    var playhead by mutableDoubleStateOf(cut.start); private set
    var playing by mutableStateOf(Playing.Off); private set
    /** A server transcode has other frames than the file: the times are the clock's then. */
    val isExact: Boolean get() = !player.isUsingTranscodeFallback

    /** Where the last seek aimed; the frame that answered it is [shown]. */
    private var aimed = if (snapsFirstFrame) MarkerCutMath.seekForShownFrame(cut.start, frame) else cut.start
    private var shown: Double? = null
    /** The newest frame on screen; not a number before the first one. */
    private var lastFrame = Double.NaN
    private var snaps = snapsFirstFrame
    private var dragging = false

    private class Seek(val number: Int, val to: Double)
    private val seeks = Channel<Seek>(Channel.CONFLATED)
    private var wanted = 0
    /** The seek the player is working on, and whether its picture has arrived. */
    private var issued = Seek(0, aimed)
    private val answered = MutableStateFlow(false)

    init {
        player.isMuted = PlayerMute.initialValue()
        player.fallbackSources = scene.transcodeFallbackURLs
        player.fallbackDeclaredDuration = scene.sceneDuration
        player.part = scene.filePart
        player.observeFrameTimes(::onFrame)
    }

    private val source = scene.originalVideoURL

    fun release() = player.release()

    suspend fun run() = coroutineScope {
        // The surface first, so the decoder starts on it instead of moving over to it.
        withTimeoutOrNull(1_000) { while (!player.hasSurface) delay(10) }
        source?.let { player.load(it, aimed, autoplay = playing != Playing.Off, prefersOriginal = true) }
        launch {
            // One seek at a time: while a finger drags, the newest position waits for the picture
            // of the one before, so the picture keeps moving instead of restarting every seek.
            for (seek in seeks) {
                issued = seek
                answered.value = false
                // ExoPlayer ignores a seek to where it already stands, so no frame would answer it.
                val stands = !player.playWhenReady && player.hasFirstFrame && abs(player.positionNow - seek.to) < 0.0015
                if (stands && (!isExact || MarkerCutMath.answers(seek.to, lastFrame, frame))) {
                    answered.value = true
                    if (isExact) onFrame(lastFrame)
                    continue
                }
                player.seek(if (stands) maxOf(0.0, seek.to - 0.002) else seek.to)
                withTimeoutOrNull(if (player.sourceKind == SourceKind.Mp4Transcode) 5_000 else 800) { answered.first { it } }
            }
        }
        while (true) {
            delay(15)
            if (playing == Playing.Off) continue
            when {
                playing == Playing.Selection && (player.didEnd || player.positionNow >= cut.end) -> { player.seek(cut.start); player.play() }
                // Paused from outside (headset, another app) or at the end of the video.
                player.didEnd || !player.playWhenReady -> pause()
                !isExact -> playhead = clock(player.positionNow)
            }
        }
    }

    private fun onFrame(time: Double) {
        lastFrame = time
        if (MarkerCutMath.answers(issued.to, time, frame)) answered.value = true
        if (playing != Playing.Off) { if (isExact) playhead = MarkerCutMath.toMillis(time); return }
        if (!isExact || !MarkerCutMath.answers(aimed, time, frame)) return
        shown = time
        snap()
    }

    /** The moved handle takes the exact time of the picture on screen. */
    private fun snap() {
        val time = shown ?: return
        if (dragging || !snaps) return
        val exact = MarkerCutMath.toMillis(time)
        playhead = exact
        when (target) {
            MarkerCutTarget.Start -> cut = MarkerCutMath.moveStart(cut, exact, frame)
            MarkerCutTarget.End -> cut = MarkerCutMath.moveEnd(cut, exact, duration, frame)
            MarkerCutTarget.Playhead -> {}
        }
    }

    /** Without exact frames nothing snaps, so the time itself is cut to the millisecond. */
    private fun clock(seconds: Double) = if (isExact) seconds else MarkerCutMath.toMillis(seconds)

    private fun show(seconds: Double) {
        if (playing != Playing.Off) { playing = Playing.Off; player.pause() }
        aimed = if (duration > 0) seconds.coerceIn(0.0, duration) else maxOf(0.0, seconds)
        shown = null
        snaps = true
        playhead = aimed
        seeks.trySend(Seek(++wanted, aimed))
    }

    /** Shows a handle's picture without changing its time. */
    fun select(handle: MarkerCutTarget) {
        target = handle
        val time = if (handle == MarkerCutTarget.End) cut.end else cut.start
        window = MarkerCutMath.reveal(window, time, duration)
        show(time)
        snaps = false
    }

    fun drag(handle: MarkerCutTarget, seconds: Double) {
        dragging = true
        target = handle
        val to = clock(seconds.coerceIn(window.from, window.to))
        cut = if (handle == MarkerCutTarget.Start) MarkerCutMath.moveStart(cut, to, frame) else MarkerCutMath.moveEnd(cut, to, duration, frame)
        show(if (handle == MarkerCutTarget.Start) cut.start else cut.end)
    }

    fun dragEnded() { dragging = false; snap() }

    fun movePlayhead(seconds: Double) { target = MarkerCutTarget.Playhead; show(clock(seconds)) }

    fun pan(by: Double) { window = MarkerCutMath.pan(window, by, duration) }
    fun centerWindow(at: Double) = pan(at - window.length / 2 - window.from)

    fun step(direction: Int) {
        if (playing != Playing.Off) pause()
        val to = if (isExact) MarkerCutMath.step(shown, aimed, direction, frame) else clock(MarkerCutMath.step(null, playhead, direction, frame))
        // The handle stops at the other one, and the picture with it.
        when (target) {
            MarkerCutTarget.Start -> { cut = MarkerCutMath.moveStart(cut, to, frame); show(cut.start) }
            MarkerCutTarget.End -> { cut = MarkerCutMath.moveEnd(cut, to, duration, frame); show(cut.end) }
            MarkerCutTarget.Playhead -> show(to)
        }
        window = MarkerCutMath.reveal(window, playhead, duration)
    }

    fun startHere() {
        cut = MarkerCutMath.startHere(cut, playhead, duration, frame)
        if (playing == Playing.Off) target = MarkerCutTarget.Start
    }

    fun endHere() {
        cut = MarkerCutMath.endHere(cut, playhead, duration, frame)
        if (playing == Playing.Off) target = MarkerCutTarget.End
    }

    fun togglePlay() { if (playing != Playing.Off) pause() else { playing = Playing.Free; player.play() } }

    fun toggleSelection() {
        if (playing == Playing.Selection) return pause()
        window = MarkerCutMath.reveal(window, cut.start, duration)
        playing = Playing.Selection
        player.seek(cut.start)
        player.play()
    }

    fun pause() {
        if (playing == Playing.Off) return
        playing = Playing.Off
        player.pause()
        target = MarkerCutTarget.Playhead
        snaps = true
        shown = lastFrame.takeIf { isExact && it.isFinite() }
        aimed = shown ?: player.positionNow
        playhead = MarkerCutMath.toMillis(aimed)
        window = MarkerCutMath.reveal(window, playhead, duration)
    }

    /** The picture at the start, for the marker's thumbnail; null when it did not come in time. */
    suspend fun captureStart(): Bitmap? {
        show(cut.start)
        snaps = false
        // Not the answer to an older seek: the queue takes this one next.
        val arrived = withTimeoutOrNull(3_000) {
            while (issued.number != wanted) delay(10)
            answered.first { it }
        } != null
        if (!arrived && isExact) return null
        // The frame was only handed to the screen: give it two refreshes to arrive there.
        delay(60)
        return runCatching { player.captureFrame(640) }.getOrNull()
    }
}

/**
 * The marker sheet's cutting room: the second player, a timeline with a handle for start and end,
 * frame steps, and the times to the millisecond. Stops [hostPlayer] (and the mini player) meanwhile.
 */
@Composable
internal fun MarkerCutEditor(state: MarkerCutState, scene: Scene, hostPlayer: StashPlayer?) {
    val p = Theme.palette
    val player = state.player
    LaunchedEffect(state) { state.run() }
    DisposableEffect(state) {
        // One video at a time; what was running goes on when the editor closes.
        val stopped = listOfNotNull(hostPlayer, MiniPlayerStore.session?.player).distinct().filter { it.playWhenReady }
        stopped.forEach { it.pause() }
        onDispose { stopped.forEach { runCatching { it.play() } } }
    }
    LifecycleEventEffect(Lifecycle.Event.ON_STOP) { state.pause() }

    Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Box(Modifier.fillMaxWidth().aspectRatio(16f / 9f).clip(RoundedCornerShape(12.dp)).background(Color.Black).clickable { state.togglePlay() }) {
            VideoSurface(player, Modifier.fillMaxSize())
            val error = player.errorMessage
            when {
                error != null -> Text(error, Modifier.align(Alignment.Center).padding(16.dp), color = Color.White, style = NativeType.bodyMedium, textAlign = TextAlign.Center)
                !player.hasPresentedFrame -> CircularProgressIndicator(Modifier.align(Alignment.Center).size(28.dp), strokeWidth = 2.dp, color = Color.White)
            }
            Row(Modifier.align(Alignment.BottomStart).fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                val paused = state.playing == MarkerCutState.Playing.Off
                Box(Modifier.size(36.dp).clip(RoundedCornerShape(50)).background(Color.Black.copy(alpha = 0.55f)), contentAlignment = Alignment.Center) {
                    Icon(if (paused) PlayerIcons.play else PlayerIcons.pause, tr(if (paused) R.string.action_play else R.string.action_pause), tint = Color.White, modifier = Modifier.size(22.dp))
                }
                androidx.compose.foundation.layout.Spacer(Modifier.weight(1f))
                Text(
                    PlaybackFormat.exactTime(state.playhead),
                    Modifier.clip(RoundedCornerShape(50)).background(Color.Black.copy(alpha = 0.55f)).padding(horizontal = 8.dp, vertical = 4.dp),
                    style = IosTypography.caption2.copy(fontWeight = FontWeight.Bold, fontFeatureSettings = "tnum"), color = Color.White, maxLines = 1,
                )
            }
        }
        // A video runs left to right in every language.
        CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
            Timeline(state, scene)
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                IconButton({ state.step(-1) }) { Icon(PlayerIcons.back, tr(R.string.previous_frame), tint = p.text) }
                val selection = state.playing == MarkerCutState.Playing.Selection
                NativeTonalButton(
                    tr(if (selection) R.string.action_pause else R.string.action_play_selection), Modifier.weight(1f),
                    leading = if (selection) PlayerIcons.pause else PlayerIcons.play,
                ) { state.toggleSelection() }
                IconButton({ state.step(1) }) { Icon(PlayerIcons.forward, tr(R.string.next_frame), tint = p.text) }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            CutTime(markerTimeLabel(R.string.action_start_time), state.cut.start, state.target == MarkerCutTarget.Start, { state.select(MarkerCutTarget.Start) }, tr(R.string.action_start_here), state::startHere, Modifier.weight(1f))
            CutTime(markerTimeLabel(R.string.end_time), state.cut.end, state.target == MarkerCutTarget.End, { state.select(MarkerCutTarget.End) }, tr(R.string.action_end_here), state::endHere, Modifier.weight(1f))
        }
        if (!state.isExact) Text(tr(R.string.hint_marker_times_may_be_off), style = NativeType.bodySmall, color = p.secondaryText)
    }
}

/** The time labels carry a colon in every language, which the marker sheet's rows do not need. */
internal fun markerTimeLabel(@androidx.annotation.StringRes id: Int): String = withoutColon(tr(id))

internal fun withoutColon(label: String): String = label.trimEnd(':', '：', ' ', '\u00A0', '\u202F')

/** One end of the selection: its time (tap shows the picture) and the button that puts it at the playhead. */
@Composable
private fun CutTime(label: String, seconds: Double, active: Boolean, onSelect: () -> Unit, hereLabel: String, onHere: () -> Unit, modifier: Modifier) {
    val p = Theme.palette
    val shape = RoundedCornerShape(12.dp)
    Column(modifier, verticalArrangement = Arrangement.spacedBy(8.dp)) {
        Column(
            Modifier.fillMaxWidth().clip(shape).background(p.background)
                .border(2.dp, if (active) nativeAccent() else Color.Transparent, shape)
                .clickable(onClick = onSelect).padding(horizontal = 12.dp, vertical = 8.dp),
        ) {
            Text(label, style = NativeType.bodySmall, color = p.secondaryText, maxLines = 1)
            Text(PlaybackFormat.exactTime(seconds), style = NativeType.bodyLarge.copy(fontFeatureSettings = "tnum"), color = p.text, maxLines = 1)
        }
        NativeTonalButton(hereLabel, Modifier.fillMaxWidth().heightIn(min = 48.dp), onClick = onHere)
    }
}

private val handleWidth = 14.dp
/** Room beside the track, so a handle at the edge of the window is still whole and easy to grab. */
private val trackInset = 20.dp

@Composable
private fun Timeline(state: MarkerCutState, scene: Scene) {
    val p = Theme.palette
    val accent = nativeAccent()
    val sprites = remember(scene.id) { SceneScrubSprites.create(scene.paths?.vtt, scene.paths?.sprite) }
    var hasSprites by remember(scene.id) { mutableStateOf(false) }
    LaunchedEffect(sprites) {
        sprites ?: return@LaunchedEffect
        sprites.prepare(this)
        while (!sprites.isUnavailable && sprites.thumbnail(0.0) == null) delay(150)
        hasSprites = !sprites.isUnavailable
    }
    Column {
        Canvas(
            Modifier.fillMaxWidth().height(56.dp).pointerInput(state) {
                val inset = trackInset.toPx()
                val reach = 28.dp.toPx()
                awaitEachGesture {
                    val down = awaitFirstDown()
                    val track = size.width - 2 * inset
                    if (track <= 0f) return@awaitEachGesture
                    val perPx = state.window.length / track
                    fun x(seconds: Double) = inset + state.window.fraction(seconds) * track
                    val handle = MarkerCutMath.handleAt(down.position.x, x(state.cut.start), x(state.cut.end), reach)
                    val slop = awaitHorizontalTouchSlopOrCancellation(down.id) { change, _ -> change.consume() }
                    if (slop == null) {
                        // No drag: a tap, unless the sheet took the finger for scrolling.
                        val up = currentEvent.changes.firstOrNull { it.id == down.id }
                        if (up != null && !up.pressed && !up.isConsumed) {
                            if (handle != null) state.select(handle)
                            else state.movePlayhead(state.window.from + (down.position.x - inset).coerceIn(0f, track) * perPx)
                        }
                        return@awaitEachGesture
                    }
                    if (handle != null) {
                        val origin = if (handle == MarkerCutTarget.Start) state.cut.start else state.cut.end
                        val from = slop.position.x
                        horizontalDrag(slop.id) { change ->
                            change.consume()
                            state.drag(handle, origin + (change.position.x - from) * perPx)
                        }
                        state.dragEnded()
                    } else horizontalDrag(slop.id) { change ->
                        state.pan(-change.positionChange().x * perPx)
                        change.consume()
                    }
                }
            },
        ) {
            val inset = trackInset.toPx()
            val track = size.width - 2 * inset
            val window = state.window
            fun x(seconds: Double) = inset + window.fraction(seconds) * track
            val radius = CornerRadius(6.dp.toPx())
            drawRoundRect(p.text.copy(alpha = 0.10f), Offset(inset, 0f), Size(track, size.height), radius)
            if (hasSprites && sprites != null) clipRect(inset, 0f, inset + track, size.height) {
                // Stills at fixed times of the video, so they travel with it when it is panned.
                val count = ceil(track / (size.height * 16 / 9)).toInt().coerceAtLeast(1)
                val step = window.length / count
                val cell = track / count
                for (k in floor(window.from / step).toInt()..ceil(window.to / step).toInt()) {
                    val image = sprites.thumbnail((k + 0.5) * step) ?: continue
                    val scale = maxOf(cell / image.width, size.height / image.height)
                    val w = (cell / scale).toInt().coerceIn(1, image.width); val h = (size.height / scale).toInt().coerceIn(1, image.height)
                    drawImage(
                        image, IntOffset((image.width - w) / 2, (image.height - h) / 2), IntSize(w, h),
                        IntOffset(floor(x(k * step)).toInt(), 0), IntSize(ceil(cell).toInt() + 1, size.height.toInt()),
                    )
                }
            }
            val left = x(state.cut.start); val right = x(state.cut.end)
            val seenLeft = left.coerceIn(inset, inset + track); val seenRight = right.coerceIn(inset, inset + track)
            val veil = Color.Black.copy(alpha = if (hasSprites) 0.55f else 0.12f)
            drawRect(veil, Offset(inset, 0f), Size(seenLeft - inset, size.height))
            drawRect(veil, Offset(seenRight, 0f), Size(inset + track - seenRight, size.height))
            if (!hasSprites) drawRect(accent.copy(alpha = 0.25f), Offset(seenLeft, 0f), Size(seenRight - seenLeft, size.height))
            val bar = 3.dp.toPx()
            drawRect(accent, Offset(seenLeft, 0f), Size(seenRight - seenLeft, bar))
            drawRect(accent, Offset(seenLeft, size.height - bar), Size(seenRight - seenLeft, bar))
            val width = handleWidth.toPx()
            fun handle(at: Float, outward: Float, active: Boolean) {
                if (at < inset - 1 || at > inset + track + 1) return
                val from = if (outward < 0) at - width else at
                drawRoundRect(accent, Offset(from, 0f), Size(width, size.height), CornerRadius(5.dp.toPx()))
                val grip = (if (active) 4.dp else 2.dp).toPx()
                drawRoundRect(Color.White, Offset(from + (width - grip) / 2, size.height * 0.3f), Size(grip, size.height * 0.4f), CornerRadius(grip / 2))
            }
            handle(left, -1f, state.target == MarkerCutTarget.Start)
            handle(right, 1f, state.target == MarkerCutTarget.End)
            val head = x(state.playhead)
            if (head in inset - 1..inset + track + 1) {
                drawRect(Color.Black.copy(alpha = 0.5f), Offset(head - 2.dp.toPx(), 0f), Size(4.dp.toPx(), size.height))
                drawRect(Color.White, Offset(head - 1.dp.toPx(), 0f), Size(2.dp.toPx(), size.height))
            }
        }
        Row(Modifier.fillMaxWidth().padding(horizontal = trackInset, vertical = 4.dp)) {
            val style = IosTypography.caption2.copy(fontFeatureSettings = "tnum")
            Text(PlaybackFormat.time(state.window.from), Modifier.weight(1f), style = style, color = p.secondaryText)
            Text(PlaybackFormat.time(state.window.to), style = style, color = p.secondaryText)
        }
        if (state.duration > state.window.length + 1) Overview(state, accent, p.text)
    }
}

/** The whole video in one line: the window's place in it; a tap or drag moves the window there. */
@Composable
private fun Overview(state: MarkerCutState, accent: Color, text: Color) {
    Canvas(
        Modifier.fillMaxWidth().height(28.dp).pointerInput(state) {
            val inset = trackInset.toPx()
            awaitEachGesture {
                val down = awaitFirstDown()
                val track = size.width - 2 * inset
                if (track <= 0f) return@awaitEachGesture
                fun moveTo(x: Float) = state.centerWindow(((x - inset) / track).coerceIn(0f, 1f) * state.duration)
                val slop = awaitHorizontalTouchSlopOrCancellation(down.id) { change, _ -> change.consume(); moveTo(change.position.x) }
                if (slop == null) {
                    val up = currentEvent.changes.firstOrNull { it.id == down.id }
                    if (up != null && !up.pressed && !up.isConsumed) moveTo(down.position.x)
                } else horizontalDrag(slop.id) { it.consume(); moveTo(it.position.x) }
            }
        },
    ) {
        val inset = trackInset.toPx()
        val track = size.width - 2 * inset
        val duration = state.duration
        fun x(seconds: Double) = inset + (seconds / duration).toFloat().coerceIn(0f, 1f) * track
        val line = 4.dp.toPx(); val thumb = 12.dp.toPx(); val mid = size.height / 2
        drawRoundRect(text.copy(alpha = 0.15f), Offset(inset, mid - line / 2), Size(track, line), CornerRadius(line / 2))
        val from = x(state.window.from); val width = maxOf(x(state.window.to) - from, 16.dp.toPx())
        drawRoundRect(text.copy(alpha = 0.35f), Offset(minOf(from, inset + track - width), mid - thumb / 2), Size(width, thumb), CornerRadius(thumb / 2))
        drawRect(accent, Offset(x(state.cut.start), mid - line / 2), Size(maxOf(x(state.cut.end) - x(state.cut.start), 2.dp.toPx()), line))
    }
}
