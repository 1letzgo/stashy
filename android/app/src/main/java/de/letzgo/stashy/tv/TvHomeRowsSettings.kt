package de.letzgo.stashy.tv

import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import de.letzgo.stashy.R
import de.letzgo.stashy.data.HomeRowConfig
import de.letzgo.stashy.data.HomeRowType
import de.letzgo.stashy.data.Prefs
import de.letzgo.stashy.data.ServerConfigManager
import de.letzgo.stashy.data.StashyPlus
import de.letzgo.stashy.data.TabManager
import de.letzgo.stashy.tr

/** iOS `applyTVHomeRowDefaultsIfNeeded`: once per server, before the TV reads the rows. */
fun ensureTvHomeRowDefaults() {
    if (ServerConfigManager.activeConfig == null) return
    TabManager.ensureLoaded()
    val key = Prefs.serverKey("HomeRowsTVDefaults_v1")
    if (Prefs.bool(key)) return
    Prefs.setBool(key, true)
    TabManager.replaceHomeRows(TvHomeRows.defaults(TabManager.homeRows))
}

/**
 * iOS: `TVHomeRowsSettingsView` (Settings › Home Rows) — which rows Home shows and in what order.
 * Select on a row opens show / hide and the moves; the row keeps the focus where it lands.
 */
@Composable
fun TvHomeRowsPage() {
    val first = remember { FocusRequester() }
    LaunchedEffect(Unit) { ensureTvHomeRowDefaults() }
    val rows = TvHomeRows.visible(TabManager.homeRows)
    val focusers = remember { HashMap<String, FocusRequester>() }
    var editing by remember { mutableStateOf<String?>(null) }
    var refocus by remember { mutableStateOf<Pair<String, Int>?>(null) }

    fun title(row: HomeRowConfig): String {
        val name = tr(TvHomeRows.titleRes(row.type))
        return if (row.type == HomeRowType.Channels && !StashyPlus.isUnlocked) "$name (stashy+)" else name
    }

    TvSettingsPage(tr(R.string.home_rows), tr(R.string.hint_choose_rows_on_home_and), firstFocus = first) {
        itemsIndexed(rows, key = { _, row -> row.id }) { index, row ->
            TvListRow(
                "${index + 1}   ${title(row)}", { editing = row.id },
                (if (index == 0) Modifier.focusRequester(first) else Modifier)
                    .focusRequester(focusers.getOrPut(row.id) { FocusRequester() })
                    .alpha(if (row.isEnabled) 1f else 0.5f),
                value = tr(if (row.isEnabled) R.string.on else R.string.off),
            )
        }
    }
    // The moved row keeps the focus, wherever it went (also when it left the visible part).
    refocus?.let { target ->
        LaunchedEffect(target) {
            kotlinx.coroutines.delay(120)
            runCatching { focusers[target.first]?.requestFocus() }
        }
    }
    val row = rows.firstOrNull { it.id == editing } ?: return
    val options = buildList {
        add(TvOption("toggle", tr(if (row.isEnabled) R.string.action_hide_from_home else R.string.action_show_on_home)))
        if (TvHomeRows.canMove(TabManager.homeRows, row.id, -1)) {
            add(TvOption("up", tr(R.string.action_move_up)))
            add(TvOption("top", tr(R.string.action_move_to_top)))
        }
        if (TvHomeRows.canMove(TabManager.homeRows, row.id, 1)) add(TvOption("down", tr(R.string.action_move_down)))
    }
    TvOptionDialog(title(row), options, null, { action ->
        val all = TabManager.homeRows
        when (action) {
            "toggle" -> { TabManager.toggleHomeRow(row.id); null }
            "up" -> TvHomeRows.move(all, row.id, -1)
            "top" -> TvHomeRows.moveToTop(all, row.id)
            else -> TvHomeRows.move(all, row.id, 1)
        }?.let { (from, to) -> TabManager.moveHomeRow(from, to) }
        refocus = row.id to (refocus?.second ?: 0) + 1
    }, { editing = null })
}
