package de.letzgo.stashy.ui.components

import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import de.letzgo.stashy.R
import de.letzgo.stashy.data.DeleteActions
import de.letzgo.stashy.data.SceneEditing
import de.letzgo.stashy.data.SceneMarker
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.StashyColors
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.tools.StashyAlert
import de.letzgo.stashy.ui.tools.showToast
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/** Outlives the dialog (and the card or row that opened it), so the delete always finishes. */
private val markerDeleteScope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

/**
 * iOS: `MarkerDeleteMenuButton` in a marker's `.contextMenu` — opened by a long press:
 * "Edit Marker", and "Delete Marker" unless Settings › Design › Editing hides it ([DeleteActions]).
 */
@Composable
fun MarkerMenu(expanded: Boolean, onDismiss: () -> Unit, onEdit: () -> Unit, onDelete: () -> Unit) {
    // Both entries need the editor role; callers offer no long press then ([canOpenMarkerMenu]).
    if (!canOpenMarkerMenu) return
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss, containerColor = Theme.palette.secondaryBackground) {
        DropdownMenuItem(
            text = { Text(tr(R.string.action_edit_marker), color = Theme.palette.text) },
            leadingIcon = { Icon(de.letzgo.stashy.ui.player.PlayerIcons.edit, null, tint = Theme.palette.text) },
            onClick = { onDismiss(); onEdit() },
        )
        if (DeleteActions.isShown) DropdownMenuItem(
            text = { Text(tr(R.string.action_delete_marker), color = StashyColors.systemRed) },
            leadingIcon = { Icon(SF.trash, null, tint = StashyColors.systemRed) },
            onClick = { onDismiss(); onDelete() },
        )
    }
}

/** Markers are shared content: a viewer may neither edit nor delete them. */
val canOpenMarkerMenu: Boolean get() = de.letzgo.stashy.data.ServerAccess.canEdit

/** "Edit Marker" for [marker] (null = closed): the Add Marker sheet, filled in and in "Custom". */
@Composable
fun MarkerEditSheet(marker: SceneMarker?, scene: de.letzgo.stashy.data.Scene? = marker?.scene, hostPlayer: de.letzgo.stashy.ui.player.StashPlayer? = null, onDismiss: () -> Unit) {
    if (marker == null || scene == null) return
    // The lists follow through `SceneMarkerUpdated`.
    androidx.compose.runtime.key(marker.id) {
        de.letzgo.stashy.ui.scene.AddMarkerSheet(scene, marker.seconds, frame = null, onDismiss = onDismiss, editing = marker, hostPlayer = hostPlayer) {}
    }
}

/**
 * iOS: `markerDeleteAlert` — the confirmation for deleting [marker] (null = closed). Deletes
 * through [SceneEditing.deleteMarker], whose `SceneMarkerDeleted` event lets every marker list,
 * the scene page and Feeds drop the marker.
 */
@Composable
fun MarkerDeleteConfirm(marker: SceneMarker?, sceneId: String? = null, onDismiss: () -> Unit) {
    marker ?: return
    StashyAlert(
        title = tr(R.string.confirm_delete_marker),
        message = tr(R.string.hint_marker_is_removed_scene_stays),
        onDismiss = onDismiss,
        confirmLabel = tr(R.string.action_delete),
        destructive = true,
        dismissLabel = tr(R.string.action_cancel),
        onConfirm = {
            onDismiss()
            markerDeleteScope.launch {
                val ok = runCatching { SceneEditing.deleteMarker(marker, sceneId) }.isSuccess
                showToast(tr(if (ok) R.string.marker_deleted else R.string.error_delete_marker))
            }
        },
    )
}
