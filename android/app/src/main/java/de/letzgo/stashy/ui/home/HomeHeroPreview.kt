package de.letzgo.stashy.ui.home

import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.currentStateAsState
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.data.TabManager
import de.letzgo.stashy.ui.player.MiniPlayerStore
import de.letzgo.stashy.ui.player.PreviewPlayer
import de.letzgo.stashy.ui.player.PreviewSurface
import de.letzgo.stashy.ui.player.ScenePreviewHold

/**
 * iOS: `HomeHeroPreview` — Hero Autoplay's player. Kept outside the card: Home's rows are lazy,
 * so the card is torn down when it scrolls out of sight; the preview keeps looping meanwhile and
 * is still where it was when the card comes back. [HomeHeroPreviewHost] starts and stops it.
 */
object HomeHeroPreview {
    internal val player = PreviewPlayer()
    internal var sceneId by mutableStateOf<String?>(null)
        private set
    internal var url by mutableStateOf<String?>(null)
        private set

    /** A long-press preview runs, or the mini player holds a scene: the hero stays still beside it. */
    internal val isBlocked: Boolean
        get() = ScenePreviewHold.isActive || MiniPlayerStore.showsNowPlaying || (MiniPlayerStore.session != null && MiniPlayerStore.isEnabled)

    /** Makes [scene] the playing hero; a no-op for the scene already playing. */
    fun play(scene: Scene) {
        if (sceneId == scene.id) return
        // Without a preview nothing plays; the card keeps its thumbnail.
        player.stop(release = true)
        sceneId = scene.id
        url = scene.previewURL
    }

    fun stop() {
        player.stop(release = true)
        sceneId = null
        url = null
    }

    fun shows(id: String): Boolean = sceneId == id && url != null && !isBlocked

    /** The running preview; the thumbnail below stays visible until the first frame. */
    @Composable
    fun Surface(modifier: Modifier) {
        PreviewSurface(player, modifier.alpha(if (player.hasFirstFrame) 1f else 0f))
    }
}

/**
 * Drives [HomeHeroPreview] while the dashboard is on screen. [hasHero] = the first row is a scene
 * row. The player is released when Home leaves, so it holds no decoder beside another video.
 */
@Composable
internal fun HomeHeroPreviewHost(hasHero: Boolean) {
    val hero = HomeHeroPreview
    val lifecycle by LocalLifecycleOwner.current.lifecycle.currentStateAsState()
    val resumed = lifecycle.isAtLeast(Lifecycle.State.RESUMED)
    val enabled = hasHero && TabManager.dashboardHeroAutoplay
    val blocked = hero.isBlocked
    val url = hero.url
    // `player` as key: the preview pool can take the player away.
    LaunchedEffect(enabled, resumed, blocked, url, hero.player.player == null) {
        when {
            !enabled -> hero.stop()
            blocked -> hero.player.stop(release = true)
            !resumed -> hero.player.stop(release = false)
            url != null -> hero.player.start(url)
        }
    }
    DisposableEffect(Unit) { onDispose { hero.player.stop(release = true) } }
}

/** The focused scene of the hero row while it should autoplay (and hands it to the player), else null. */
@Composable
internal fun heroAutoplaySceneId(isHero: Boolean, scenes: List<Scene>, focusedIndex: Int): String? {
    val focused = if (isHero && TabManager.dashboardHeroAutoplay) scenes.getOrNull(focusedIndex) ?: scenes.firstOrNull() else null
    LaunchedEffect(focused?.id) { if (focused != null) HomeHeroPreview.play(focused) }
    return focused?.id
}
