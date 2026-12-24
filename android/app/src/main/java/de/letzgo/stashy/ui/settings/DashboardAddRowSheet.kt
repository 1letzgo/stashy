package de.letzgo.stashy.ui.settings

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import de.letzgo.stashy.R
import de.letzgo.stashy.data.FilterMode
import de.letzgo.stashy.data.HomeRowConfig
import de.letzgo.stashy.data.SavedFiltersStore
import de.letzgo.stashy.data.SortCatalog
import de.letzgo.stashy.data.TabManager
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.NativeButton
import de.letzgo.stashy.ui.NativeDivider
import de.letzgo.stashy.ui.NativeGroup
import de.letzgo.stashy.ui.NativeListItem
import de.letzgo.stashy.ui.NativeSectionHeader
import de.letzgo.stashy.ui.NativeSheetTopBar
import de.letzgo.stashy.ui.NativeTextField
import de.letzgo.stashy.ui.NativeType
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.nativeAccent

/** Kinds a custom dashboard row can show. */
private val rowKinds = listOf(FilterMode.Scenes, FilterMode.Performers, FilterMode.Studios, FilterMode.Galleries)

private fun kindLabel(mode: FilterMode): String = when (mode) {
    FilterMode.Performers -> tr(R.string.performers)
    FilterMode.Studios -> tr(R.string.studios)
    FilterMode.Galleries -> tr(R.string.galleries)
    else -> tr(R.string.scenes)
}

/** "Scenes · My filter" below a custom row's title; the kind alone when the filter is gone. */
internal fun HomeRowConfig.customCaption(): String {
    val mode = FilterMode.from(filterMode)
    val source = if (filterId != null) SavedFiltersStore.byId[filterId]?.name else SortCatalog.option(mode, sortRaw)?.label
    return listOfNotNull(kindLabel(mode), source).joinToString(" · ")
}

/** iOS: `AddDashboardRowSheet` — a dashboard row from a saved filter or from a sort. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun DashboardAddRowSheet(onDismiss: () -> Unit) {
    val p = Theme.palette
    var fromFilter by remember { mutableStateOf(true) }
    var mode by remember { mutableStateOf(FilterMode.Scenes) }
    /** Id of the chosen filter, or raw value of the chosen sort. */
    var selected by remember { mutableStateOf<String?>(null) }
    var title by remember { mutableStateOf("") }
    /** The title the last choice filled in; an own title is never replaced. */
    var autoTitle by remember { mutableStateOf("") }

    fun clearSelection() {
        selected = null
        if (title == autoTitle) title = ""
        autoTitle = ""
    }
    fun select(id: String, name: String) {
        selected = id
        val next = "${kindLabel(mode)} - $name"
        if (title.isBlank() || title == autoTitle) title = next
        autoTitle = next
    }

    LaunchedEffect(Unit) { SavedFiltersStore.load() }
    ModalBottomSheet(
        onDismissRequest = onDismiss, sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true), containerColor = p.background,
    ) {
        Column(Modifier.fillMaxSize().navigationBarsPadding().imePadding()) {
            NativeSheetTopBar(tr(R.string.action_add_row), onClose = onDismiss)
            Column(
                Modifier.weight(1f).verticalScroll(rememberScrollState()).padding(horizontal = 16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                NativeSectionHeader(tr(R.string.build_from))
                Segmented(listOf(true, false), fromFilter, { if (it) tr(R.string.filter) else tr(R.string.action_sort) }) {
                    if (it != fromFilter) { clearSelection(); fromFilter = it }
                }
                NativeSectionHeader(tr(R.string.kind))
                Segmented(rowKinds, mode, ::kindLabel) { if (it != mode) { clearSelection(); mode = it } }

                NativeSectionHeader(if (fromFilter) tr(R.string.saved_filter) else tr(R.string.action_sort))
                val choices = if (fromFilter) SavedFiltersStore.forMode(mode).map { it.id to it.name }
                else SortCatalog.choices(mode).filter { !it.isForYou }.map { it.raw to it.label }
                NativeGroup {
                    if (choices.isEmpty()) Text(
                        if (SavedFiltersStore.isLoading) tr(R.string.loading_filters) else tr(R.string.hint_no_saved_filters_of_this),
                        style = NativeType.bodyMedium, color = p.secondaryText, modifier = Modifier.padding(16.dp),
                    )
                    choices.forEachIndexed { i, (id, name) ->
                        NativeListItem(name, onClick = { select(id, name) }, trailing = {
                            if (id == selected) Icon(SF.checkmark, null, tint = nativeAccent())
                        })
                        if (i < choices.lastIndex) NativeDivider()
                    }
                }
                NativeTextField(title, { title = it }, tr(R.string.title), Modifier.padding(vertical = 8.dp))
            }
            NativeButton(tr(R.string.action_add), Modifier.fillMaxWidth().padding(16.dp), enabled = selected != null) {
                val id = selected ?: return@NativeButton
                val rowTitle = title.trim().ifEmpty { autoTitle }
                TabManager.addCustomHomeRow(rowTitle, mode, filterId = id.takeIf { fromFilter }, sortRaw = id.takeIf { !fromFilter })
                onDismiss()
            }
        }
    }
}
