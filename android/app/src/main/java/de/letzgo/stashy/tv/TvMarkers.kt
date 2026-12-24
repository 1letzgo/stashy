package de.letzgo.stashy.tv

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.tv.material3.Text
import de.letzgo.stashy.R
import de.letzgo.stashy.data.Net
import de.letzgo.stashy.data.SceneMarker
import de.letzgo.stashy.data.ScenesRepository
import de.letzgo.stashy.tr
import kotlinx.coroutines.launch

/**
 * iOS: `TVMarkersView` — the marker catalogue. Select plays the marker's scene from the marker,
 * with the scene's marker rail in the player's options panel. Not part of stashy+.
 */
@Composable
fun TvMarkersGrid(model: TvCatalogModel<SceneMarker>) {
    /** Marker whose scene is being fetched: shows a spinner and swallows further clicks. */
    var opening by remember { mutableStateOf<String?>(null) }

    fun open(marker: SceneMarker) {
        val slim = marker.scene ?: return
        if (opening != null) return
        opening = marker.id
        model.scope.launch {
            // The list's scene has no markers and few fields; without the full one the slim one still plays.
            val scene = runCatching { ScenesRepository.scene(slim.id) }.getOrNull() ?: slim
            opening = null
            // Left meanwhile.
            if (TvNav.selected != TvRootTab.Markers || TvNav.top(TvRootTab.Markers) != null) return@launch
            val playback = TvPlaybackModel()
            playback.setup(scene, marker.seconds)
            TvNav.push(TvScenePlayerRoute(playback) { scene })
        }
    }

    TvCatalogGrid(
        model, pt(410), 4, emptyIcon = TvIcons.bookmark, emptyTitle = tr(R.string.empty_markers_found),
        loadingText = tr(R.string.loading_markers), errorTitle = tr(R.string.error_loading_markers),
    ) { marker, modifier -> TvMarkerTile(marker, opening == marker.id, { open(marker) }, modifier) }
}

@Composable
private fun TvMarkerTile(marker: SceneMarker, opening: Boolean, onClick: () -> Unit, modifier: Modifier) {
    var focused by remember { mutableStateOf(false) }
    Column(Modifier.width(pt(410))) {
        TvCardButton(onClick, modifier.onFocusChanged { focused = it.isFocused }) {
            Box(Modifier.width(pt(410)).height(pt(230)).clip(RoundedCornerShape(pt(10)))) {
                TvImage(marker.screenshotURL, Modifier.fillMaxSize(), TvIcons.bookmarkOutline)
                TvFocusPreview((marker.preview ?: marker.stream)?.takeIf { it.isNotBlank() }?.let { Net.signed(it) }, focused)
                Row(Modifier.fillMaxWidth().padding(pt(12)).align(Alignment.TopStart), horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.Top) {
                    marker.primaryTag?.name?.let { TvPill(it, Modifier.weight(1f, fill = false).padding(end = pt(8)), uppercase = true) } ?: Spacer(Modifier)
                    TvPill(TvFormat.time(marker.seconds), mono = true)
                }
                if (opening) Box(Modifier.matchParentSize().background(Color.Black.copy(alpha = 0.4f)), contentAlignment = Alignment.Center) { TvSpinner(pt(48)) }
            }
        }
        Column(Modifier.fillMaxWidth().padding(top = pt(10))) {
            Text(marker.displayTitle, style = TvType.body.copy(fontWeight = FontWeight.SemiBold), color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
            marker.scene?.let { scene ->
                Text(scene.displayTitle, style = TvType.caption, color = TvColors.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (scene.performers.isNotEmpty()) {
                    Text(scene.performers.take(3).joinToString(", ") { it.name }, style = TvType.caption, color = TvColors.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
    }
}
