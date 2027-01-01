package de.letzgo.stashy.tv

import android.view.KeyEvent as AndroidKeyEvent
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.TransformOrigin
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.style.TextOverflow
import androidx.tv.material3.Icon
import androidx.tv.material3.Text
import coil3.compose.AsyncImage
import coil3.imageLoader
import coil3.request.ImageRequest
import coil3.size.Scale
import de.letzgo.stashy.R
import de.letzgo.stashy.data.ImageViewing
import de.letzgo.stashy.data.Prefs
import de.letzgo.stashy.data.StashImage
import de.letzgo.stashy.tr
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

/**
 * iOS: `TVImageSlideshowView` — the images of a list one after the other with a crossfade and a slow
 * zoom. Play/Pause holds it, Left / Right step, Select opens rating / O / interval, Up / Down show
 * the info, Back closes ([onLeave] gets the image on screen). Not part of stashy+.
 */
class TvImageSlideshowRoute(
    private val title: String,
    private val images: () -> List<StashImage>,
    private val loadMore: () -> Unit,
    private val hasMore: () -> Boolean,
    startId: String? = null,
    private val edits: TvImageEdits = TvImageEdits(),
    private val onLeave: (String) -> Unit = {},
) : TvRoute {
    override val key = "slideshow.${System.nanoTime()}"
    override val fullScreen = true
    override val focus = TvFocusMemory()
    private var currentId by mutableStateOf(startId)
    private var paused by mutableStateOf(false)
    private var menuOpen by mutableStateOf(false)
    private var interval by mutableIntStateOf(TvSlideshow.interval(Prefs.float(TvSlideshow.INTERVAL_KEY, TvSlideshow.DEFAULT_INTERVAL.toFloat()).toInt()))
    private var hudVisible by mutableStateOf(true)
    private var hudTick by mutableIntStateOf(0)

    private fun index(list: List<StashImage>) = list.indexOfFirst { it.id == currentId }.coerceAtLeast(0)

    private fun step(delta: Int): Boolean {
        val list = images()
        val index = index(list)
        val next = TvSlideshow.step(index, list.size, delta, hasMore())
        if (delta > 0 && TvSlideshow.needsMore(next ?: index, list.size, hasMore())) loadMore()
        if (next != null) currentId = list[next].id
        return next != null
    }

    private fun showHud() { hudVisible = true; hudTick++ }

    private fun cycleInterval() {
        interval = TvSlideshow.nextInterval(interval)
        Prefs.setFloat(TvSlideshow.INTERVAL_KEY, interval.toFloat())
        showHud()
    }

    private fun close() {
        images().getOrNull(index(images()))?.let { onLeave(it.id) }
        TvNav.pop()
    }

    @Composable
    override fun Content() {
        val list = images()
        val index = index(list)
        val image = list.getOrNull(index)?.let { edits.current(it) }
        val context = LocalContext.current
        val metrics = context.resources.displayMetrics
        val spacePortrait = LocalConfiguration.current.let { it.screenHeightDp > it.screenWidthDp }
        val requester = remember { FocusRequester() }
        val scope = rememberCoroutineScope()
        val view = LocalView.current
        DisposableEffect(view) { view.keepScreenOn = true; onDispose { view.keepScreenOn = false } }
        BackHandler { close() }

        fun fills(item: StashImage): Boolean =
            ImageViewing.scaling.fills(item.visualFiles?.firstOrNull()?.let { (it.height ?: 0) > (it.width ?: 0) } ?: false, spacePortrait)

        // Same request for showing and preloading, so the preloaded picture is the one shown.
        fun request(item: StashImage) = ImageRequest.Builder(context).data(item.imageURL ?: item.thumbnailURL)
            .size(metrics.widthPixels, metrics.heightPixels).scale(if (fills(item)) Scale.FILL else Scale.FIT).build()

        LaunchedEffect(image?.id, paused, menuOpen, interval) {
            if (image == null || paused || menuOpen) return@LaunchedEffect
            coroutineScope {
                val next = TvSlideshow.step(index, list.size, 1, hasMore())?.let { images().getOrNull(it) }
                val preload = next?.let { async { runCatching { context.imageLoader.execute(request(it)) } } }
                delay(interval * 1000L)
                // A slow next picture gets a little longer instead of a black screen.
                if (preload != null) withTimeoutOrNull(8_000) { preload.await() }
                preload?.cancel()
            }
            // At the end of what is loaded: wait for the next page, then start over.
            var waited = 0
            while (!step(1)) {
                if (images().size <= 1 && !hasMore()) return@LaunchedEffect
                delay(250)
                waited += 250
                if (waited >= 8_000) { images().firstOrNull()?.let { currentId = it.id }; return@LaunchedEffect }
            }
        }
        LaunchedEffect(hudTick, paused, menuOpen) {
            if (paused || menuOpen) return@LaunchedEffect
            delay(3_000)
            hudVisible = false
        }

        Box(
            Modifier.fillMaxSize().background(ImageViewing.backdropColor(image?.let { it.thumbnailURL ?: it.imageURL })).clipToBounds().focusRequester(requester).onKeyEvent { event ->
                if (event.type != KeyEventType.KeyDown) return@onKeyEvent false
                when (event.nativeKeyEvent.keyCode) {
                    AndroidKeyEvent.KEYCODE_DPAD_CENTER, AndroidKeyEvent.KEYCODE_ENTER, AndroidKeyEvent.KEYCODE_NUMPAD_ENTER -> { if (image != null) menuOpen = true; true }
                    AndroidKeyEvent.KEYCODE_MEDIA_PLAY_PAUSE, AndroidKeyEvent.KEYCODE_SPACE -> { paused = !paused; showHud(); true }
                    AndroidKeyEvent.KEYCODE_MEDIA_PLAY -> { paused = false; showHud(); true }
                    AndroidKeyEvent.KEYCODE_MEDIA_PAUSE -> { paused = true; showHud(); true }
                    AndroidKeyEvent.KEYCODE_DPAD_LEFT -> { step(-1); showHud(); true }
                    AndroidKeyEvent.KEYCODE_DPAD_RIGHT -> { step(1); showHud(); true }
                    AndroidKeyEvent.KEYCODE_DPAD_UP, AndroidKeyEvent.KEYCODE_DPAD_DOWN -> { showHud(); true }
                    else -> false
                }
            }.focusable(),
        ) {
            if (image != null) {
                Crossfade(image.id, animationSpec = tween(1_000), label = "slideshow") { id ->
                    // The outgoing picture is looked up by its own id.
                    val item = remember(id) { images().firstOrNull { it.id == id } } ?: return@Crossfade
                    val zoom = remember { Animatable(1f) }
                    val anchor = remember { TvSlideshow.anchor(images().indexOfFirst { it.id == id }.coerceAtLeast(0)) }
                    var failed by remember { mutableStateOf(false) }
                    LaunchedEffect(paused, menuOpen, interval) {
                        if (paused || menuOpen) return@LaunchedEffect
                        // Goes on through the fade out, from wherever a pause left it.
                        val rest = (TvSlideshow.ZOOM - zoom.value) / (TvSlideshow.ZOOM - 1f)
                        zoom.animateTo(TvSlideshow.ZOOM, tween(((interval + 1) * 1000 * rest).toInt().coerceAtLeast(1), easing = LinearEasing))
                    }
                    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                        if (failed) Icon(TvIcons.warning, null, Modifier.size(pt(64)), tint = TvColors.secondary)
                        else AsyncImage(
                            remember(id) { request(item) }, null,
                            Modifier.fillMaxSize().graphicsLayer {
                                scaleX = zoom.value; scaleY = zoom.value
                                transformOrigin = TransformOrigin(anchor.first, anchor.second)
                            },
                            contentScale = if (fills(item)) ContentScale.Crop else ContentScale.Fit, onError = { failed = true },
                        )
                    }
                }
                AnimatedVisibility(hudVisible || paused, Modifier.align(Alignment.BottomCenter), enter = fadeIn(), exit = fadeOut()) { Hud(image, index, list.size) }
            }
            if (menuOpen && image != null) {
                // Rating and O count of an image are shared content: not for viewers.
                val canRate = de.letzgo.stashy.data.ServerAccess.canEdit
                TvOptionDialog(
                    tr(if (canRate) R.string.rating else R.string.slideshow), if (canRate) tvRatingOptions() else emptyList(), TvFormat.stars(image.rating100),
                    { stars -> scope.launch { edits.rate(image, stars) }; showHud() }, { menuOpen = false },
                    extra = listOfNotNull(
                        if (canRate) tr(R.string.action_add_o) to { scope.launch { edits.addO(image) }; showHud() } else null,
                        tr(R.string.every_arg, "$interval s") to { cycleInterval() },
                        // For remotes without a Play/Pause key.
                        tr(if (paused) R.string.action_play else R.string.action_pause) to { paused = !paused; showHud() },
                    ),
                )
            }
        }
        TvRequestFocus(requester, "slideshow")
    }

    @Composable
    private fun Hud(image: StashImage, index: Int, count: Int) {
        Column(
            Modifier.fillMaxWidth().background(Brush.verticalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.8f)))).padding(horizontal = pt(60), vertical = pt(40)),
            verticalArrangement = Arrangement.spacedBy(pt(12)),
        ) {
            Text(image.tvDisplayTitle ?: title, style = TvType.title3, color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Row(horizontalArrangement = Arrangement.spacedBy(pt(20)), verticalAlignment = Alignment.CenterVertically) {
                val stars = TvFormat.stars(image.rating100)
                Icon(TvIcons.star, null, Modifier.size(pt(24)), tint = if (stars > 0) TvColors.star else TvColors.secondary)
                Text("$stars", style = TvType.headline, color = Color.White)
                Text("${tr(R.string.o_count)} ${image.oCounter ?: 0}", style = TvType.headline, color = Color.White)
                Text("${index + 1} / $count", style = TvType.headline, color = TvColors.secondary)
                TvPill(tr(if (paused) R.string.paused else R.string.playing))
                TvPill(tr(R.string.every_arg, "$interval s"))
                Spacer(Modifier.weight(1f))
                Text(tr(R.string.hint_browse_pause_click_speed_menu), style = TvType.caption, color = TvColors.secondary, maxLines = 1)
            }
        }
    }
}
