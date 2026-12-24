package de.letzgo.stashy.tv

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.sp
import androidx.tv.material3.Icon
import androidx.tv.material3.Text
import de.letzgo.stashy.R
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.data.tools.SimilarScenes
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.uniqueItemsIndexed
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * iOS: `TVSimilarScenesModel` (`TVSimilarScenes.swift`, stashy+) — the "Similar Scenes" row of a
 * scene page and the Up Next offer when a video started from there ends. The scenes come from
 * [SimilarScenes.findOnServer], like Apple TV.
 */
class TvSimilarScenesModel(private val scope: CoroutineScope) {
    companion object { const val COUNTDOWN_SECONDS = 10 }

    var scenes by mutableStateOf<List<Scene>>(emptyList()); private set
    var isLoading by mutableStateOf(false); private set
    /** Up Next: the scene offered over the finished video, null while nothing is offered. */
    var upNext by mutableStateOf<Scene?>(null); private set
    var countdown by mutableIntStateOf(COUNTDOWN_SECONDS); private set

    /** The metadata [scenes] was looked up with. */
    private var loadedSignature: String? = null
    private var requestedSignature: String? = null
    private var nowPlaying: Scene? = null
    private val playedIds = LinkedHashSet<String>()
    private var player: TvPlaybackModel? = null
    private var countdownJob: Job? = null

    /** iOS `load(for:)`: keeps the row on screen while a fuller version of the scene is ranked. */
    suspend fun load(scene: Scene) {
        if (!SimilarScenes.isActiveOnTv) {
            scenes = emptyList(); isLoading = false; loadedSignature = null; requestedSignature = null
            return
        }
        val signature = SimilarScenes.signature(scene)
        if (signature == loadedSignature) return
        requestedSignature = signature
        if (scenes.isEmpty()) isLoading = true
        val found = SimilarScenes.findOnServer(scene)
        // Superseded by a newer version of the scene: that lookup reports instead.
        if (requestedSignature != signature) return
        scenes = found
        loadedSignature = signature
        isLoading = false
    }

    /** iOS `beginPlayback(of:)`: a new session; the end of the video offers the next scene. */
    fun beginPlayback(scene: Scene, model: TvPlaybackModel) {
        cancelUpNext()
        nowPlaying = scene
        playedIds.clear()
        playedIds += scene.id
        player = model
        model.onPlaybackEnded = { onEnded() }
    }

    private fun onEnded() {
        val ended = nowPlaying ?: return
        if (!SimilarScenes.isActiveOnTv || upNext != null) return
        countdownJob?.cancel()
        countdownJob = scope.launch {
            val candidates = scenes.takeIf { it.isNotEmpty() && loadedSignature == SimilarScenes.signature(ended) }
                ?: SimilarScenes.findOnServer(ended)
            // The user moved on while the lookup ran: replayed the video or closed the player.
            if (nowPlaying?.id != ended.id || player?.player?.didEnd != true) return@launch
            upNext = TvUpNext.pick(candidates, playedIds) { it.streamURL != null } ?: return@launch
            countdown = COUNTDOWN_SECONDS
            while (countdown > 0) {
                delay(1000)
                countdown--
            }
            playUpNext()
        }
    }

    /** iOS `playUpNext()`: hands the running player over to the offered scene. */
    fun playUpNext() {
        val next = upNext ?: return
        val job = countdownJob
        countdownJob = null
        upNext = null
        nowPlaying = next
        playedIds += next.id
        player?.playNext(next)
        // Last: the countdown itself runs this function.
        job?.cancel()
    }

    fun cancelUpNext() {
        countdownJob?.cancel()
        countdownJob = null
        upNext = null
    }

    /** The player closed. */
    fun endSession() {
        cancelUpNext()
        nowPlaying = null
        playedIds.clear()
        player?.onPlaybackEnded = null
        player = null
    }
}

/**
 * iOS: `TVSimilarScenesSection` — header with spinner or count and the scene cards. The scene
 * page leaves the item out while the feature is locked or nothing was found.
 */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun TvSimilarScenesSection(model: TvSimilarScenesModel, onOpen: (Scene) -> Unit) {
    val memory = LocalTvFocusMemory.current
    Column(verticalArrangement = Arrangement.spacedBy(pt(20))) {
        Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(pt(16))) {
            Icon(TvIcons.similar, null, Modifier.size(pt(34)), tint = TvColors.tint)
            Text(tr(R.string.similar_scenes), style = TvType.title3.copy(fontWeight = FontWeight.Bold), color = Color.White)
            if (model.isLoading) TvSpinner(pt(30)) else TvPill("${model.scenes.size}")
        }
        if (model.scenes.isNotEmpty()) {
            LazyRow(Modifier.focusRestorer(), horizontalArrangement = Arrangement.spacedBy(pt(30)), contentPadding = PaddingValues(horizontal = pt(20), vertical = pt(24))) {
                uniqueItemsIndexed(model.scenes, { it.id }) { _, scene ->
                    TvSceneTile(scene, { onOpen(scene) }, if (memory != null) Modifier.tvFocusMemory(memory, "similar.${scene.id}") else Modifier)
                }
            }
        }
    }
}

/**
 * iOS: `TVUpNextOverlay` — "Up Next" over the finished video: the scene, Play Now with the
 * countdown (focused) and Cancel. Back closes only this card.
 */
@Composable
fun TvUpNextOverlay(model: TvSimilarScenesModel) {
    // Kept while the card fades out.
    var shown by remember { mutableStateOf<Scene?>(null) }
    val upNext = model.upNext
    if (upNext != null && shown?.id != upNext.id) shown = upNext
    AnimatedVisibility(upNext != null, Modifier.fillMaxSize(), enter = fadeIn(), exit = fadeOut()) {
        val scene = shown ?: return@AnimatedVisibility
        val playFocus = remember { FocusRequester() }
        Box(
            Modifier.fillMaxSize().background(Brush.horizontalGradient(listOf(Color.Transparent, Color.Black.copy(alpha = 0.85f)))),
            contentAlignment = Alignment.BottomEnd,
        ) {
            Column(Modifier.padding(pt(90)).width(pt(560)), verticalArrangement = Arrangement.spacedBy(pt(20))) {
                Text(tr(R.string.up_next_similar_scene), style = TvType.body.copy(fontSize = 13.sp, fontWeight = FontWeight.SemiBold), color = Color.White.copy(alpha = 0.7f))
                TvImage(scene.thumbnailURL, Modifier.width(pt(560)).height(pt(315)).clip(RoundedCornerShape(pt(10))), TvIcons.filmOutline)
                Text(
                    scene.title?.takeIf { it.isNotBlank() } ?: tr(R.string.untitled_scene),
                    style = TvType.title3.copy(fontSize = 17.sp, fontWeight = FontWeight.Bold), color = Color.White, maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                scene.studio?.let { Text(it.name, style = TvType.body.copy(fontSize = 12.sp), color = Color.White.copy(alpha = 0.65f), maxLines = 1) }
                Row(horizontalArrangement = Arrangement.spacedBy(pt(24))) {
                    TvButton({ model.playUpNext() }, Modifier.focusRequester(playFocus)) {
                        Icon(TvIcons.play, null, Modifier.size(pt(28)))
                        Text(tr(R.string.action_play_now_arg, model.countdown), style = TvType.headline, maxLines = 1)
                    }
                    TvButton({ model.cancelUpNext() }) { Text(tr(R.string.action_cancel), style = TvType.headline, maxLines = 1) }
                }
            }
        }
        LaunchedEffect(scene.id) {
            // The player's remote layer leaves in the same frame; ask until the button is placed.
            repeat(5) {
                delay(60)
                if (runCatching { playFocus.requestFocus() }.isSuccess) return@LaunchedEffect
            }
        }
    }
    if (upNext != null) BackHandler { model.cancelUpNext() }
}
