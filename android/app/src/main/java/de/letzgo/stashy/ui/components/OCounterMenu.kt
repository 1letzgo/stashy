package de.letzgo.stashy.ui.components

import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.NativeConfirmDialog
import de.letzgo.stashy.ui.StashyColors
import de.letzgo.stashy.ui.player.PlayerIcons

/**
 * iOS `oCounterRemovalMenu` — the one long-press menu of every O-counter (scene page, Feeds,
 * image posts, image viewer): remove one, or reset after a confirmation, since the server
 * deletes all entries with their dates. With a single entry "Remove one" says it all.
 */
@Composable
fun OCounterMenu(expanded: Boolean, count: Int, onDismiss: () -> Unit, onDecrement: () -> Unit, onReset: () -> Unit) {
    var confirmReset by remember { mutableStateOf(false) }
    DropdownMenu(expanded, onDismissRequest = onDismiss) {
        if (count > 0) {
            DropdownMenuItem(
                text = { Text(tr(R.string.action_remove_one_o)) }, leadingIcon = { Icon(PlayerIcons.minusCircle, null) },
                onClick = { onDismiss(); onDecrement() },
            )
            if (count > 1) DropdownMenuItem(
                text = { Text(tr(R.string.action_reset_o_count_arg, count), color = StashyColors.systemRed) },
                leadingIcon = { Icon(PlayerIcons.reset, null, tint = StashyColors.systemRed) },
                onClick = { onDismiss(); confirmReset = true },
            )
        } else DropdownMenuItem(text = { Text(tr(R.string.empty_o_recorded)) }, onClick = onDismiss, enabled = false)
    }
    if (confirmReset) NativeConfirmDialog(
        tr(R.string.confirm_reset_o_count), tr(R.string.hint_all_arg_recorded_o_entries, count),
        onDismiss = { confirmReset = false }, confirmLabel = tr(R.string.action_remove_all_arg, count), destructive = true,
    ) { confirmReset = false; onReset() }
}
