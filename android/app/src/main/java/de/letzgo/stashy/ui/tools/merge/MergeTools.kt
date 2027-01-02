package de.letzgo.stashy.ui.tools.merge

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.bottomBarContentPadding
import de.letzgo.stashy.ui.scaledIconSize
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.PlaylistPlay
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.MergeType
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import de.letzgo.stashy.data.ServerConfigManager
import de.letzgo.stashy.data.tools.MergePerformer
import de.letzgo.stashy.data.tools.MergePreset
import de.letzgo.stashy.data.tools.MergePresetEntry
import de.letzgo.stashy.data.tools.MergePresetStore
import de.letzgo.stashy.data.tools.MergeItemIndex
import de.letzgo.stashy.data.tools.MergeRepository
import de.letzgo.stashy.data.tools.MergeSort
import de.letzgo.stashy.data.tools.MergeStudio
import de.letzgo.stashy.data.tools.MergeTag
import de.letzgo.stashy.data.tools.MergeableItem
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.Chevron
import de.letzgo.stashy.ui.IosTypography
import de.letzgo.stashy.ui.NativeSearchField
import de.letzgo.stashy.ui.NativeTextField
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.NativeDivider
import de.letzgo.stashy.ui.NativeGroup
import de.letzgo.stashy.ui.NativeListItem
import de.letzgo.stashy.ui.NativeSearchField
import de.letzgo.stashy.ui.NativeSectionHeader
import de.letzgo.stashy.ui.NativeType
import de.letzgo.stashy.ui.nativeAccent
import de.letzgo.stashy.ui.Tokens
import de.letzgo.stashy.ui.tools.NoServerPlaceholder
import de.letzgo.stashy.ui.tools.SmallSpinner
import de.letzgo.stashy.ui.tools.StashyAlert
import de.letzgo.stashy.ui.tools.ToolsTokens
import de.letzgo.stashy.ui.tools.showToast
import de.letzgo.stashy.ui.tools.toolsTopPadding
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch

// iOS: `MergeTools.swift` (`MergeToolsView`, `MergeDestinationSheet`, `StudioMergeToolsView`)
// and `TagMergeToolsView.swift`.

/** iOS: `MergeToolsConfig` — everything that differs between tags, studios and performers. */
class MergeToolsConfig<T : MergeableItem>(
    /** Only for the template key (`tags`, `studios`, `performers`). */
    val kind: String,
    val loadAll: suspend () -> List<T>,
    val merge: suspend (sourceIds: List<String>, destinationId: String) -> Unit,
    /** After a successful merge (invalidate caches …). */
    val didMerge: () -> Unit = {},
) {
    // One key per sentence and kind: an inserted "tag"/"studio" would stay English in every
    // translation and rarely fits the grammar of the sentence around it.
    private fun <V> pick(tags: V, studios: V, performers: V): V = when (kind) {
        "tags" -> tags
        "performers" -> performers
        else -> studios
    }
    val title: String get() = tr(pick(R.string.tags, R.string.studios, R.string.performers))
    val searchPrompt: String get() = tr(pick(R.string.placeholder_search_tags, R.string.placeholder_search_studios, R.string.placeholder_search_performers))
    val confirmTitle: String get() = tr(pick(R.string.confirm_merge_tags, R.string.confirm_merge_studios, R.string.confirm_merge_performers))
    val emptyServerText: String get() = tr(pick(R.string.hint_this_server_has_no_tags, R.string.hint_this_server_has_no_studios, R.string.hint_this_server_has_no_performers))
    val mergeAction: String get() = tr(pick(R.string.action_merge_tags, R.string.action_merge_studios, R.string.action_merge_performers))
    val loadError: String get() = tr(pick(R.string.error_load_tags, R.string.error_load_studios, R.string.error_load_performers))
    val noServerText: String get() = tr(pick(R.string.hint_connect_to_stash_server_to_merge_tags, R.string.hint_connect_to_stash_server_to_merge_studios, R.string.hint_connect_to_stash_server_to_merge_performers))
    /** "1 tag" / "3 studios" / "2 performers". */
    fun counted(count: Int): String = tr(
        if (count == 1) pick(R.string.arg_count_tag, R.string.arg_count_studio, R.string.arg_count_performer)
        else pick(R.string.arg_count_tags, R.string.arg_count_studios, R.string.arg_count_performers),
        count,
    )
}

/** iOS: `MergeToolsLayout`. */
private object MergeToolsLayout {
    /** Rows added per reveal step. */
    const val PAGE_SIZE = 50
    /** Template pills and the run-all button share one height. */
    val presetPillHeight: Dp = 44.dp
}

/**
 * iOS: `TagMergeToolsView` — merges several tags into one. Stash rewrites everything that points
 * at the sources (`tagsMerge`) and deletes them.
 */
@Composable
fun TagMergeToolView(topPadding: Dp = toolsTopPadding()) {
    val config = remember {
        MergeToolsConfig<MergeTag>(
            kind = "tags",
            loadAll = { MergeRepository.fetchEveryTagForMerge() },
            merge = { sources, destination -> MergeRepository.mergeTags(sources, destination) },
        )
    }
    MergeToolsView(config, topPadding)
}

/**
 * iOS: `StudioMergeToolsView` — Stash has no `studiosMerge`; [MergeRepository.mergeStudios] moves
 * scenes, galleries, images, groups and child studios by bulk update and deletes the sources.
 */
@Composable
fun StudioMergeToolView(topPadding: Dp = toolsTopPadding()) {
    val config = remember {
        MergeToolsConfig<MergeStudio>(
            kind = "studios",
            loadAll = { MergeRepository.fetchEveryStudioForMerge() },
            merge = { sources, destination -> MergeRepository.mergeStudios(sources, destination) },
        )
    }
    MergeToolsView(config, topPadding)
}

/**
 * iOS: `PerformerMergeToolsView` — [MergeRepository.mergePerformers] moves everything and keeps the
 * sources' names, links and details on the destination. Needs Stash 0.31 (`ToolsTab.groups`).
 */
@Composable
fun PerformerMergeToolView(topPadding: Dp = toolsTopPadding()) {
    val config = remember {
        MergeToolsConfig<MergePerformer>(
            kind = "performers",
            loadAll = { MergeRepository.fetchEveryPerformerForMerge() },
            merge = { sources, destination -> MergeRepository.mergePerformers(sources, destination) },
        )
    }
    MergeToolsView(config, topPadding)
}

/**
 * iOS: `MergeToolsView` — load once, filter locally. Pinned header (destination, templates, list
 * heading), a card list with the search as first row, and the merge bar at the bottom.
 */
@Composable
fun <T : MergeableItem> MergeToolsView(config: MergeToolsConfig<T>, topPadding: Dp = toolsTopPadding()) {
    if (ServerConfigManager.activeConfig == null) {
        NoServerPlaceholder(Icons.Filled.MergeType, config.noServerText)
        return
    }
    // Each server has its own list and templates.
    key(ServerConfigManager.activeConfig?.id) { MergeToolsContent(config, topPadding) }
}

private data class RunnablePreset<T>(val preset: MergePreset, val destination: T, val sources: List<T>)

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun <T : MergeableItem> MergeToolsContent(config: MergeToolsConfig<T>, topPadding: Dp) {
    val p = Theme.palette
    val tint = Appearance.tint
    val scope = rememberCoroutineScope()
    val haptics = LocalHapticFeedback.current
    val presets = remember { MergePresetStore(config.kind) }

    var allItems by remember { mutableStateOf<List<T>>(emptyList()) }
    // Set together with `allItems`; templates resolve their entries through it.
    var itemIndex by remember { mutableStateOf(MergeItemIndex<T>()) }
    var isLoading by remember { mutableStateOf(false) }
    var visibleCount by remember { mutableIntStateOf(MergeToolsLayout.PAGE_SIZE) }
    var searchText by remember { mutableStateOf("") }
    var sources by remember { mutableStateOf<Set<String>>(emptySet()) }
    var destination by remember { mutableStateOf<T?>(null) }
    var showingDestinationPicker by remember { mutableStateOf(false) }
    var showingConfirmation by remember { mutableStateOf(false) }
    var showingRunAllConfirmation by remember { mutableStateOf(false) }
    var showingSavePrompt by remember { mutableStateOf(false) }
    var showingSaveChoice by remember { mutableStateOf(false) }
    var presetName by remember { mutableStateOf("") }
    var presetToDelete by remember { mutableStateOf<MergePreset?>(null) }
    // Last applied template — "Save" then offers to update it.
    var activePreset by remember { mutableStateOf<MergePreset?>(null) }
    var isMerging by remember { mutableStateOf(false) }

    fun setItems(items: List<T>) {
        allItems = items
        itemIndex = MergeItemIndex(items)
    }

    // Selected first: with few visible rows the order decides what stays reachable.
    val filtered: List<T> = run {
        val base = allItems.filter { it.id != destination?.id }
        // Chosen sources stay listed whatever the search says.
        val matches = if (searchText.isEmpty()) base else base.filter { it.id in sources || it.name.contains(searchText, ignoreCase = true) }
        matches.sortedWith { l, r ->
            val ls = l.id in sources
            val rs = r.id in sources
            if (ls != rs) (if (ls) -1 else 1) else MergeSort.compare(l.name, r.name)
        }
    }
    val selectedSources: List<T> = allItems.filter { it.id in sources }
    val canMerge = destination != null && sources.isNotEmpty() && !isMerging
    val canSavePreset = (destination != null || activePreset != null) && sources.isNotEmpty() && !isMerging
    val hasSelection = destination != null || sources.isNotEmpty() || searchText.isNotEmpty()

    fun resolveSources(preset: MergePreset): Pair<List<T>, List<MergePresetEntry>> {
        val destinationId = itemIndex.resolve(preset.destination)?.id
        val resolved = mutableListOf<T>()
        val unresolved = mutableListOf<MergePresetEntry>()
        val seen = mutableSetOf<String>()
        for (entry in preset.sources) {
            val item = itemIndex.resolve(entry)
            if (item == null) { unresolved.add(entry); continue }
            // What points at the destination is already merged.
            if (item.id == destinationId || !seen.add(item.id)) continue
            resolved.add(item)
        }
        return resolved to unresolved
    }

    /** Entries of the applied template that are missing on the server — they stay in it. */
    fun missingPresetSources(): List<MergePresetEntry> {
        val active = activePreset ?: return emptyList()
        return active.sources.filter { itemIndex.resolve(it) == null }
    }

    fun runnablePresets(): List<RunnablePreset<T>> = presets.presets.mapNotNull { preset ->
        val dest = itemIndex.resolve(preset.destination) ?: return@mapNotNull null
        val resolved = resolveSources(preset).first
        if (resolved.isEmpty()) null else RunnablePreset(preset, dest, resolved)
    }

    fun presetSubtitle(preset: MergePreset, missing: Int): String {
        val total = preset.sources.size
        val counted = tr(if (total == 1) R.string.arg_count_source else R.string.arg_count_sources, total)
        if (allItems.isEmpty()) return counted
        return tr(R.string.hint_arg_of_arg_on_server, total - missing, counted)
    }

    fun load() {
        visibleCount = MergeToolsLayout.PAGE_SIZE
        isLoading = true
        scope.launch {
            try {
                val items = config.loadAll()
                setItems(items.sortedWith(MergeSort.byName()))
                isLoading = false
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                isLoading = false
                showToast(config.loadError)
            }
        }
    }

    fun entry(item: T) = MergePresetEntry(item.id, item.name, item.mergeStashIds)

    fun isPresetActive(preset: MergePreset): Boolean {
        val dest = destination ?: return false
        val resolvedDest = itemIndex.resolve(preset.destination) ?: return false
        if (dest.id != resolvedDest.id) return false
        return sources == resolveSources(preset).first.map { it.id }.toSet()
    }

    fun apply(preset: MergePreset) {
        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
        val (resolved, unresolved) = resolveSources(preset)
        val resolvedDest = itemIndex.resolve(preset.destination)
        destination = resolvedDest
        sources = resolved.map { it.id }.toSet()
        searchText = ""
        activePreset = preset
        val missingNames = unresolved.map { it.displayName }.toMutableList()
        if (resolvedDest == null) missingNames.add(0, preset.destination.displayName)
        if (missingNames.isNotEmpty()) {
            val shown = missingNames.take(3).joinToString(", ")
            val rest = missingNames.size - minOf(3, missingNames.size)
            showToast(tr(R.string.hint_not_on_this_server_kept, shown, if (rest > 0) " " + tr(R.string.arg_plus_more, rest) else ""), long = true)
        }
    }

    fun savePreset() {
        val dest = destination ?: return
        if (sources.isEmpty()) return
        val name = presetName.trim()
        if (name.isEmpty()) return
        val preset = MergePreset(name = name, destination = entry(dest), sources = selectedSources.map { entry(it) } + missingPresetSources())
        presets.save(preset)
        activePreset = preset
        showToast(tr(R.string.template_saved))
    }

    fun updateActivePreset() {
        val active = activePreset ?: return
        if (sources.isEmpty()) return
        // Destination missing on the server: the stored one stays.
        val destEntry = destination?.let { entry(it) } ?: active.destination
        presets.update(active.id, destEntry, selectedSources.map { entry(it) } + missingPresetSources())
        activePreset = presets.presets.firstOrNull { it.id == active.id }
        showToast(tr(R.string.template_updated))
    }

    fun clearSelection() {
        sources = emptySet()
        destination = null
        searchText = ""
        activePreset = null
    }

    fun toggle(item: T) {
        sources = if (item.id in sources) sources - item.id else sources + item.id
    }

    fun merge() {
        val dest = destination ?: return
        if (sources.isEmpty()) return
        // In list order: the first source that has a value fills the destination's gaps.
        val sourceIds = selectedSources.map { it.id }
        if (sourceIds.isEmpty()) return
        val mergedCount = sourceIds.size
        isMerging = true
        scope.launch {
            try {
                config.merge(sourceIds, dest.id)
                isMerging = false
                sources = emptySet()
                setItems(allItems.filterNot { it.id in sourceIds })
                config.didMerge()
                showToast(tr(R.string.arg_merged_into_arg, config.counted(mergedCount), dest.name))
                load()
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                isMerging = false
                showToast(tr(R.string.action_merge_failed_arg, e.message), long = true)
            }
        }
    }

    /** Runs every template in turn; the index is refreshed after each one. */
    fun runAllPresets() {
        val jobs = runnablePresets()
        if (jobs.isEmpty() || isMerging) return
        isMerging = true
        sources = emptySet()
        destination = null
        activePreset = null
        scope.launch {
            var mergedTotal = 0
            val failed = mutableListOf<String>()
            for (job in jobs) {
                val resolvedNow = resolveSources(job.preset).first
                if (resolvedNow.isEmpty()) continue
                val wanted = resolvedNow.mapTo(mutableSetOf()) { it.id }
                val sourceIds = allItems.filter { it.id in wanted }.map { it.id }
                try {
                    config.merge(sourceIds, job.destination.id)
                    mergedTotal += sourceIds.size
                    setItems(allItems.filterNot { it.id in sourceIds })
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    failed.add(job.preset.name)
                }
            }
            isMerging = false
            if (mergedTotal > 0) config.didMerge()
            if (failed.isEmpty()) {
                showToast(tr(R.string.arg_merged_from_arg_templates, config.counted(mergedTotal), jobs.size))
            } else {
                val more = if (failed.size > 3) " " + tr(R.string.arg_plus_more, failed.size - 3) else ""
                showToast(tr(R.string.arg_merged_failed_arg, mergedTotal, failed.take(3).joinToString(", ") + more), long = true)
            }
            load()
        }
    }

    LaunchedEffect(Unit) { if (allItems.isEmpty()) load() }
    LaunchedEffect(searchText) { visibleCount = MergeToolsLayout.PAGE_SIZE }

    Column(Modifier.fillMaxSize().background(p.background)) {
        // MARK: Pinned header — destination, templates and list heading stay visible.
        Column(
            Modifier.fillMaxWidth()
                .background(p.background)
                .padding(horizontal = ToolsTokens.contentPadding)
                .padding(top = topPadding + ToolsTokens.menuTopPadding),
        ) {
            DestinationField(destination?.name, destination?.mergeUsageSummary) { showingDestinationPicker = true }

            if (presets.presets.isNotEmpty()) {
                val runnable = runnablePresets().size
                Row(
                    Modifier.fillMaxWidth().padding(top = Tokens.Spacing.xs),
                    horizontalArrangement = Arrangement.spacedBy(Tokens.Spacing.xs),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    // Icon only: the pills carry the names, this must not look like another template.
                    val runEnabled = runnable > 0 && !isMerging
                    Box(
                        Modifier.width(40.dp).height(MergeToolsLayout.presetPillHeight)
                            .clip(RoundedCornerShape(50))
                            .background(p.secondaryBackground)
                            .clickable(enabled = runEnabled) { showingRunAllConfirmation = true },
                        contentAlignment = Alignment.Center,
                    ) {
                        Icon(
                            Icons.AutoMirrored.Filled.PlaylistPlay, tr(R.string.action_run_all_templates),
                            tint = if (runnable > 0) tint else p.secondaryText, modifier = Modifier.size(20.dp),
                        )
                    }
                    LazyRow(horizontalArrangement = Arrangement.spacedBy(Tokens.Spacing.xs)) {
                        items(presets.presets, key = { it.id }) { preset ->
                            val active = isPresetActive(preset)
                            val missing = resolveSources(preset).second.size
                            val fg = if (active) Color.White else p.text
                            Column(
                                Modifier.heightIn(min = MergeToolsLayout.presetPillHeight)
                                    .clip(RoundedCornerShape(50))
                                    .background(if (active) tint else p.secondaryBackground)
                                    // Long press → delete (with confirmation).
                                    .combinedClickable(
                                        onClick = { apply(preset) },
                                        onLongClick = {
                                            haptics.performHapticFeedback(HapticFeedbackType.LongPress)
                                            presetToDelete = preset
                                        },
                                    )
                                    .padding(horizontal = Tokens.Spacing.sm, vertical = 4.dp),
                                verticalArrangement = Arrangement.spacedBy(1.dp, Alignment.CenterVertically),
                            ) {
                                Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp)) {
                                    Icon(SF.bookmarkFill, null, tint = fg, modifier = Modifier.size(scaledIconSize(11.dp)))
                                    Text(preset.name, style = IosTypography.footnote.copy(fontWeight = FontWeight.Medium), color = fg, maxLines = 1)
                                }
                                Text(
                                    presetSubtitle(preset, missing), style = IosTypography.caption2,
                                    color = fg, maxLines = 1, modifier = Modifier.alpha(0.75f),
                                )
                            }
                        }
                    }
                }
            }

            NativeSearchField(searchText, { searchText = it }, config.searchPrompt, Modifier.padding(top = Tokens.Spacing.sm))

            // Category heading over the list, Settings style.
            NativeSectionHeader(config.title, Modifier.padding(top = 12.dp))
        }

        // MARK: List card — search as first row, then the rows it filters.
        val shown = filtered.take(visibleCount)
        val showsMoreFooter = shown.isNotEmpty() && (visibleCount < filtered.size || isLoading)
        LazyColumn(
            Modifier.weight(1f).fillMaxWidth(),
            contentPadding = PaddingValues(start = ToolsTokens.contentPadding, end = ToolsTokens.contentPadding, bottom = Tokens.Spacing.sm),
        ) {
            when {
                isLoading && allItems.isEmpty() -> item(key = "loading") {
                    Row(
                        Modifier.fillMaxWidth().background(p.secondaryBackground, cardShape(true, true)).padding(vertical = Tokens.Spacing.lg),
                        horizontalArrangement = Arrangement.spacedBy(Tokens.Spacing.xs, Alignment.CenterHorizontally),
                        verticalAlignment = Alignment.CenterVertically,
                    ) {
                        SmallSpinner()
                        Text(tr(R.string.loading_ellipsis), style = IosTypography.subheadline, color = p.secondaryText)
                    }
                }
                filtered.isEmpty() -> item(key = "empty") {
                    Text(
                        if (allItems.isEmpty()) config.emptyServerText else tr(R.string.empty_matches),
                        style = NativeType.bodyMedium, color = p.secondaryText,
                        modifier = Modifier.fillMaxWidth().background(p.secondaryBackground, cardShape(true, true)).padding(16.dp),
                    )
                }
                else -> {
                    itemsIndexed(shown, key = { _, item -> "row-" + item.id }) { index, item ->
                        if (index == shown.lastIndex) {
                            LaunchedEffect(item.id, filtered.size) {
                                if (visibleCount < filtered.size) visibleCount += MergeToolsLayout.PAGE_SIZE
                            }
                        }
                        val last = index == shown.lastIndex && !showsMoreFooter
                        Column(Modifier.fillMaxWidth().background(p.secondaryBackground, cardShape(index == 0, last))) {
                            if (index > 0) NativeDivider()
                            MergeItemRow(item.name, item.mergeUsageSummary, checked = item.id in sources) { toggle(item) }
                        }
                    }
                    if (showsMoreFooter) item(key = "more") {
                        Column(Modifier.fillMaxWidth().background(p.secondaryBackground, cardShape(false, true))) {
                            NativeDivider()
                            NativeListItem(tr(R.string.loading_more), headlineColor = p.secondaryText, leading = { SmallSpinner() })
                        }
                    }
                }
            }
        }

        // MARK: Merge bar
        Column(
            Modifier.fillMaxWidth().background(p.background)
                .padding(horizontal = ToolsTokens.contentPadding)
                .padding(top = Tokens.Spacing.sm, bottom = bottomBarContentPadding()),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(Tokens.Spacing.xs),
        ) {
            val dest = destination
            if (canMerge && dest != null) {
                Text("${config.counted(sources.size)} → ${dest.name}", style = IosTypography.caption, color = p.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(Tokens.Spacing.sm), verticalAlignment = Alignment.CenterVertically) {
                Row(
                    Modifier.weight(1f)
                        .alpha(if (canMerge || isMerging) 1f else 0.5f)
                        .clip(RoundedCornerShape(Tokens.Radius.button))
                        .background(tint)
                        .clickable(enabled = canMerge) { showingConfirmation = true }
                        .padding(vertical = Tokens.Spacing.sm),
                    horizontalArrangement = Arrangement.spacedBy(Tokens.Spacing.xs, Alignment.CenterHorizontally),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (isMerging) SmallSpinner(Color.White)
                    Text(if (isMerging) tr(R.string.loading_merging) else config.mergeAction, style = IosTypography.body.copy(fontWeight = FontWeight.SemiBold), color = Color.White)
                }
                MergeSecondaryButton(tr(R.string.action_save), canSavePreset) {
                    val active = activePreset
                    if (active != null && presets.presets.any { it.id == active.id }) {
                        showingSaveChoice = true
                    } else {
                        presetName = destination?.name ?: ""
                        showingSavePrompt = true
                    }
                }
                MergeSecondaryButton(tr(R.string.action_clear), hasSelection && !isMerging) { clearSelection() }
            }
        }
    }

    // MARK: Sheets & alerts

    if (showingDestinationPicker) {
        MergeDestinationSheet(
            items = allItems,
            excludedIds = sources,
            sectionTitle = config.title,
            onPick = { picked ->
                destination = picked
                sources = sources - picked.id
                showingDestinationPicker = false
            },
            onCancel = { showingDestinationPicker = false },
        )
    }

    if (showingConfirmation) {
        val dest = destination
        StashyAlert(
            title = config.confirmTitle,
            message = dest?.let { tr(R.string.hint_arg_will_be_merged_into, selectedSources.joinToString(", ") { s -> s.name }, it.name) } ?: "",
            onDismiss = { showingConfirmation = false },
            confirmLabel = tr(R.string.action_merge), destructive = true, dismissLabel = tr(R.string.action_cancel),
            onConfirm = { showingConfirmation = false; merge() },
        )
    }

    if (showingRunAllConfirmation) {
        val runnable = runnablePresets()
        val sourceCount = runnable.sumOf { it.sources.size }
        val skipped = presets.presets.size - runnable.size
        var text = tr(R.string.hint_arg_of_arg_templates_have, runnable.size, presets.presets.size) +
            tr(R.string.hint_arg_will_be_merged, config.counted(sourceCount))
        if (skipped > 0) text += tr(if (skipped == 1) R.string.hint_one_template_nothing_to_do else R.string.hint_arg_templates_nothing_to_do, skipped)
        text += tr(R.string.this_cannot_be_undone)
        StashyAlert(
            title = tr(R.string.confirm_run_all_templates), message = text,
            onDismiss = { showingRunAllConfirmation = false },
            confirmLabel = tr(R.string.action_merge_all), destructive = true, dismissLabel = tr(R.string.action_cancel),
            onConfirm = { showingRunAllConfirmation = false; runAllPresets() },
        )
    }

    if (showingSavePrompt) {
        MergeSavePrompt(
            name = presetName,
            onNameChange = { presetName = it },
            onSave = { showingSavePrompt = false; savePreset() },
            onCancel = { showingSavePrompt = false },
        )
    }

    presetToDelete?.let { preset ->
        StashyAlert(
            title = tr(R.string.confirm_delete_template),
            message = tr(R.string.hint_arg_will_be_removed_from, preset.name),
            onDismiss = { presetToDelete = null },
            confirmLabel = tr(R.string.action_delete), destructive = true, dismissLabel = tr(R.string.action_cancel),
            onConfirm = {
                presets.delete(preset)
                if (activePreset?.id == preset.id) activePreset = null
                presetToDelete = null
            },
        )
    }

    if (showingSaveChoice) {
        val active = activePreset
        val actions = buildList<Pair<String, () -> Unit>> {
            if (active != null) add(tr(R.string.action_update_arg, active.name) to { showingSaveChoice = false; updateActivePreset() })
            add(tr(R.string.action_save_as_new) to {
                showingSaveChoice = false
                presetName = destination?.name ?: ""
                showingSavePrompt = true
            })
        }
        MergeChoiceDialog(tr(R.string.action_save_template), actions) { showingSaveChoice = false }
    }
}

/** Slice of a [de.letzgo.stashy.ui.NativeGroup] for lazily emitted rows (same 16 dp corners). */
private fun cardShape(first: Boolean, last: Boolean): RoundedCornerShape {
    val r = 16.dp
    return RoundedCornerShape(
        topStart = if (first) r else 0.dp, topEnd = if (first) r else 0.dp,
        bottomStart = if (last) r else 0.dp, bottomEnd = if (last) r else 0.dp,
    )
}

/** The destination picker — first row of the header, a one-row Material group. */
@Composable
private fun DestinationField(name: String?, summary: String?, onClick: () -> Unit) {
    NativeGroup {
        if (name != null) {
            NativeListItem(
                name,
                supporting = listOfNotNull(tr(R.string.action_merge_into), summary).joinToString(" · "),
                icon = SF.arrowTriangleMerge,
                onClick = onClick,
            )
        } else {
            NativeListItem(tr(R.string.action_merge_into_menu), icon = SF.arrowTriangleMerge, headlineColor = Theme.palette.secondaryText, onClick = onClick)
        }
    }
}

/** One list row: name, usage line, checkmark when selected as a source. */
@Composable
private fun MergeItemRow(name: String, summary: String, checked: Boolean, onClick: () -> Unit) {
    NativeListItem(
        name, supporting = summary, onClick = onClick,
        trailing = if (checked) ({ Icon(Icons.Filled.Check, null, tint = nativeAccent(), modifier = Modifier.size(24.dp)) }) else null,
    )
}

@Composable
private fun MergeSecondaryButton(title: String, enabled: Boolean, onClick: () -> Unit) {
    val p = Theme.palette
    Text(
        title,
        style = IosTypography.body.copy(fontWeight = FontWeight.SemiBold), color = p.text,
        modifier = Modifier
            .alpha(if (enabled) 1f else 0.4f)
            .clip(RoundedCornerShape(Tokens.Radius.button))
            .background(p.secondaryBackground)
            .clickable(enabled = enabled, onClick = onClick)
            .padding(horizontal = Tokens.Spacing.md, vertical = Tokens.Spacing.sm),
    )
}

/** iOS: `.alert("Save template") { TextField("Name") … }`. */
@Composable
private fun MergeSavePrompt(name: String, onNameChange: (String) -> Unit, onSave: () -> Unit, onCancel: () -> Unit) {
    val p = Theme.palette
    val tint = Appearance.tint
    AlertDialog(
        onDismissRequest = onCancel,
        containerColor = p.secondaryBackground,
        titleContentColor = p.text,
        title = { Text(tr(R.string.action_save_template), style = IosTypography.headline) },
        text = {
            NativeTextField(name, onNameChange, label = null, placeholder = tr(R.string.name), autoCorrect = true)
        },
        confirmButton = { TextButton(onClick = onSave) { Text(tr(R.string.action_save), color = tint, fontWeight = FontWeight.SemiBold) } },
        dismissButton = { TextButton(onClick = onCancel) { Text(tr(R.string.action_cancel), color = tint) } },
    )
}

/** iOS alert with several stacked buttons plus Cancel. */
@Composable
private fun MergeChoiceDialog(title: String, actions: List<Pair<String, () -> Unit>>, onCancel: () -> Unit) {
    val p = Theme.palette
    val tint = Appearance.tint
    AlertDialog(
        onDismissRequest = onCancel,
        containerColor = p.secondaryBackground,
        titleContentColor = p.text,
        title = { Text(title, style = IosTypography.headline) },
        confirmButton = {
            Column(horizontalAlignment = Alignment.End) {
                actions.forEach { (label, action) ->
                    TextButton(onClick = action) { Text(label, color = tint, fontWeight = FontWeight.SemiBold) }
                }
                TextButton(onClick = onCancel) { Text(tr(R.string.action_cancel), color = tint) }
            }
        },
    )
}

/**
 * iOS: `MergeDestinationSheet` — same search form as the tool page, filtered locally, items handed
 * over from the tool page so nothing is loaded here.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun <T : MergeableItem> MergeDestinationSheet(
    items: List<T>,
    excludedIds: Set<String>,
    sectionTitle: String,
    onPick: (T) -> Unit,
    onCancel: () -> Unit,
) {
    val p = Theme.palette
    val state = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var searchText by remember { mutableStateOf("") }
    var visibleCount by remember { mutableIntStateOf(MergeToolsLayout.PAGE_SIZE) }
    LaunchedEffect(searchText) { visibleCount = MergeToolsLayout.PAGE_SIZE }
    val filtered = items.filter { it.id !in excludedIds }.let { base ->
        if (searchText.isEmpty()) base else base.filter { it.name.contains(searchText, ignoreCase = true) }
    }
    val shown = filtered.take(visibleCount)

    ModalBottomSheet(onDismissRequest = onCancel, sheetState = state, containerColor = p.background) {
        Column(Modifier.fillMaxSize().statusBarsPadding()) {
            // iOS: `stashyModalSheetChrome("Merge into", onBack:)` → Material sheet top bar.
            de.letzgo.stashy.ui.NativeSheetTopBar(tr(R.string.action_merge_into), onClose = onCancel, closeDescription = tr(R.string.action_cancel))
            LazyColumn(Modifier.weight(1f).fillMaxWidth(), contentPadding = PaddingValues(horizontal = 16.dp, vertical = 8.dp)) {
                item(key = "search") {
                    NativeSearchField(searchText, { searchText = it }, tr(R.string.placeholder_search), Modifier.padding(bottom = 12.dp))
                }
                item(key = "header") { NativeSectionHeader(sectionTitle) }
                val more = visibleCount < filtered.size
                itemsIndexed(shown, key = { _, item -> item.id }) { index, item ->
                    if (index == shown.lastIndex) {
                        LaunchedEffect(item.id, filtered.size) {
                            if (visibleCount < filtered.size) visibleCount += MergeToolsLayout.PAGE_SIZE
                        }
                    }
                    Column(Modifier.fillMaxWidth().background(p.secondaryBackground, cardShape(index == 0, index == shown.lastIndex && !more))) {
                        if (index > 0) NativeDivider()
                        MergeItemRow(item.name, item.mergeUsageSummary, checked = false) { onPick(item) }
                    }
                }
                if (more) item(key = "more") {
                    Column(Modifier.fillMaxWidth().background(p.secondaryBackground, cardShape(shown.isEmpty(), true))) {
                        if (shown.isNotEmpty()) NativeDivider()
                        NativeListItem(tr(R.string.loading_more), headlineColor = p.secondaryText, leading = { SmallSpinner() })
                    }
                }
                item { Spacer(Modifier.height(32.dp)) }
            }
        }
    }
}
