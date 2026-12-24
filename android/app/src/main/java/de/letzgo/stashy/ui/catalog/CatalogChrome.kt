package de.letzgo.stashy.ui.catalog

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.bottomBarContentPadding
import de.letzgo.stashy.ui.uniqueItemsIndexed
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import de.letzgo.stashy.data.ServerConfigManager
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.IosTypography
import de.letzgo.stashy.ui.NativeType
import de.letzgo.stashy.ui.nativeAccent
import androidx.compose.material3.Badge
import androidx.compose.material3.BadgedBox
import androidx.compose.material3.ExtendedFloatingActionButton
import androidx.compose.material3.InputChip
import androidx.compose.material3.InputChipDefaults
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.SideEffect
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.input.nestedscroll.NestedScrollConnection
import androidx.compose.ui.input.nestedscroll.NestedScrollSource
import androidx.compose.ui.input.nestedscroll.nestedScroll
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.floatingShadow
import de.letzgo.stashy.ui.stashyGlass
import de.letzgo.stashy.ui.filter.CatalogListQuickBar
import de.letzgo.stashy.ui.filter.bleedHorizontally
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.SelectAll

/** iOS: `CatalogChromeSlot`. */
data class CatalogChromeSlot(
    val icon: ImageVector,
    val isActive: Boolean = false,
    val contentDescription: String,
    val action: () -> Unit,
)

/** iOS: `CatalogQuickFilterMenuModel` — slot 2 opens a menu instead of acting directly. */
data class CatalogQuickFilterMenu(
    val isActive: Boolean,
    val contentDescription: String,
    val items: List<QuickMenuItem>,
)

/** One entry of the quick filter menu; `header` rows are section titles (iOS sub-menus, flattened). */
data class QuickMenuItem(val title: String, val checked: Boolean = false, val header: Boolean = false, val divider: Boolean = false, val action: () -> Unit = {})

/**
 * iOS: `CatalogSlotSet` — quick filter · contextual · filter & sort (always far right). All of
 * them sit right-pinned in the Home tab strip; there is no floating bar and no columns toggle
 * (the 1/2 per row choice lives in Settings).
 */
data class CatalogSlots(
    val quickFilter: CatalogQuickFilterMenu? = null,
    val contextual: CatalogChromeSlot? = null,
    val filterSort: CatalogChromeSlot? = null,
    /** iOS `CatalogSelectionChrome`: while active it replaces the other slots (Images multi-select). */
    val selection: CatalogSelectionChrome? = null,
)

/** iOS: `CatalogSelectionChrome` — count · Select all · Delete · Done while selecting. */
data class CatalogSelectionChrome(
    val isActive: Boolean,
    val count: Int,
    val isDeleting: Boolean,
    val onDone: () -> Unit,
    val onSelectAll: () -> Unit,
    val onDelete: () -> Unit,
)

/**
 * Catalog actions of the visible catalog root, shown in the trailing slot of the Home
 * [de.letzgo.stashy.ui.NativeTabStrip] (`CatalogsScreen`). Published by [CatalogScaffold].
 */
object CatalogTopActions {
    var slots by mutableStateOf<CatalogSlots?>(null)
    /** The open catalog root's controller while the Home breadcrumb shows its sort and settings ([HomeBreadcrumbStrip]). */
    var controller by mutableStateOf<CatalogController<*>?>(null)
    internal var owner: Any? = null

    val hasActions: Boolean get() = slots?.let { it.quickFilter != null || it.contextual != null || it.filterSort != null || it.selection?.isActive == true } == true
}

/**
 * Android pattern for catalog roots (replaces the iOS `FloatingActionBar` / `CatalogSlotBar`):
 * quick menu, contextual slot and the filter & sort ("Settings") button as app-bar icons pinned
 * at the right of the tab strip (active = `Appearance.tint`, menus as anchored `DropdownMenu`s
 * like [de.letzgo.stashy.ui.TopBarMenuAction]); filter & sort always far right.
 */
@Composable
fun CatalogTopActionIcons(slots: CatalogSlots) {
    slots.selection?.takeIf { it.isActive }?.let { SelectionActions(it); return }
    slots.quickFilter?.let { QuickFilterAction(it) }
    slots.contextual?.let { TopBarSlot(it) }
    slots.filterSort?.let { FilterSortAction(it) }
}

/** Filter & sort ("Settings") button: slider icon, tinted with a dot while a filter / non-default state is set. */
@Composable
internal fun FilterSortAction(slot: CatalogChromeSlot) {
    val accent = nativeAccent()
    androidx.compose.material3.IconButton(onClick = slot.action) {
        BadgedBox(badge = { if (slot.isActive) Badge(containerColor = accent) }) {
            Icon(slot.icon, slot.contentDescription, tint = if (slot.isActive) accent else Theme.palette.text)
        }
    }
}

/** Selection mode actions in the Home strip: "N selected", Select all, Delete (red), Done. */
@Composable
private fun SelectionActions(sel: CatalogSelectionChrome) {
    val p = Theme.palette
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(tr(R.string.arg_selected_count, sel.count), style = NativeType.labelLarge, color = p.secondaryText, maxLines = 1, modifier = Modifier.padding(horizontal = 4.dp))
        de.letzgo.stashy.ui.TopBarAction(Icons.Filled.SelectAll, tr(R.string.action_select_all), tint = p.text, enabled = !sel.isDeleting, onClick = sel.onSelectAll)
        de.letzgo.stashy.ui.TopBarAction(
            SF.trash, tr(R.string.action_delete), tint = if (sel.count > 0) de.letzgo.stashy.ui.StashyColors.systemRed else p.tertiaryText,
            enabled = sel.count > 0, busy = sel.isDeleting, onClick = sel.onDelete,
        )
        androidx.compose.material3.TextButton(onClick = sel.onDone) { Text(tr(R.string.action_done), style = NativeType.labelLarge, color = de.letzgo.stashy.ui.textAccent()) }
    }
}

@Composable
private fun TopBarSlot(slot: CatalogChromeSlot) {
    de.letzgo.stashy.ui.TopBarAction(slot.icon, slot.contentDescription, tint = if (slot.isActive) Appearance.tint else Theme.palette.text, onClick = slot.action)
}

@Composable
private fun QuickFilterAction(menu: CatalogQuickFilterMenu) {
    val p = Theme.palette
    de.letzgo.stashy.ui.TopBarMenuAction(SF.line3HorizontalDecrease, menu.contentDescription, tint = if (menu.isActive) Appearance.tint else p.text) { dismiss ->
        menu.items.forEach { item ->
            when {
                item.divider -> HorizontalDivider(color = p.separator)
                item.header -> Text(item.title, Modifier.padding(horizontal = 16.dp, vertical = 6.dp), style = NativeType.labelMedium, color = p.secondaryText)
                else -> DropdownMenuItem(
                    text = { Text(item.title, color = p.text) },
                    trailingIcon = if (item.checked) ({ Icon(SF.checkmark, null, tint = p.text) }) else null,
                    onClick = { dismiss(); item.action() },
                )
            }
        }
    }
}

/** iOS: `SearchClearChip` — Material input chip with the active search term; tap clears it. */
@Composable
fun SearchClearChip(text: String, onClear: () -> Unit, modifier: Modifier = Modifier) {
    val p = Theme.palette
    InputChip(
        selected = true, onClick = onClear, modifier = modifier,
        label = { Text(text, style = NativeType.labelLarge, maxLines = 1) },
        leadingIcon = { Icon(SF.magnifyingglass, null, Modifier.size(18.dp)) },
        trailingIcon = { Icon(SF.xmark, tr(R.string.action_clear_search), Modifier.size(18.dp)) },
        colors = InputChipDefaults.inputChipColors(
            selectedContainerColor = p.secondaryBackground, selectedLabelColor = p.text,
            selectedLeadingIconColor = p.secondaryText, selectedTrailingIconColor = p.text,
        ),
    )
}

/**
 * iOS: `StatusPlaceholderView` (ConnectionErrorView / SharedEmptyStateView) — the one empty /
 * error state of catalogs, feeds, search and tools. [message] adds a line below the title.
 */
@Composable
fun StatusPlaceholder(
    icon: ImageVector, title: String, buttonText: String? = null, onAction: (() -> Unit)? = null,
    modifier: Modifier = Modifier.fillMaxSize(), message: String? = null,
) {
    Column(
        modifier.padding(24.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(20.dp, Alignment.CenterVertically),
    ) {
        Icon(icon, null, tint = nativeAccent(), modifier = Modifier.size(64.dp))
        Text(title, style = NativeType.titleLarge, color = Theme.palette.text, textAlign = TextAlign.Center)
        if (!message.isNullOrEmpty()) Text(message, style = NativeType.bodyMedium, color = Theme.palette.secondaryText, textAlign = TextAlign.Center)
        if (buttonText != null && onAction != null) de.letzgo.stashy.ui.NativeButton(buttonText, onClick = onAction)
    }
}

/**
 * iOS: `ConnectionErrorView` — "Server not reachable" with a retry. Without a server there is
 * nothing to retry: the button then leads to Settings, where one is added.
 */
@Composable
fun ConnectionErrorState(modifier: Modifier = Modifier.fillMaxSize(), onRetry: () -> Unit) {
    val hasServer = ServerConfigManager.activeConfig != null
    StatusPlaceholder(
        SF.server, tr(R.string.server_not_reachable),
        if (hasServer) tr(R.string.action_retry_connection) else tr(R.string.action_open_settings),
        if (hasServer) onRetry else { { de.letzgo.stashy.ui.Nav.select(de.letzgo.stashy.ui.MainTab.Settings) } },
        modifier,
    )
}

/** iOS: `StandardLoadingView(message:)`. */
@Composable
fun StandardLoading(message: String, modifier: Modifier = Modifier.fillMaxSize()) {
    Column(modifier, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterVertically)) {
        CircularProgressIndicator(color = Theme.palette.secondaryText)
        Text(message, style = NativeType.bodyMedium, color = Theme.palette.secondaryText)
    }
}

/** Gutter of the catalog grids (Material: 16 dp margins, 8–12 dp gutters). */
val CatalogGridGutter: Dp = 12.dp

/** Texts of a catalog's empty / loading states (iOS per view). */
data class CatalogTexts(val loading: String, val emptyIcon: ImageVector, val emptyTitle: String, val emptyButton: String)

/**
 * Shared body of every catalog root (iOS: the `ZStack` of ConnectionErrorView / StandardLoadingView /
 * empty state / grid + `stashyCatalogChrome`): grid with pull-to-refresh and infinite scroll,
 * search chip, filter sheet host; the slots go to the Home tab strip ([CatalogTopActions]). [columns] maps the available width (dp) to
 * a column count; [header] / [extraSheetCards] are optional.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun <T> CatalogScaffold(
    controller: CatalogController<T>,
    texts: CatalogTexts,
    slots: CatalogSlots,
    columns: (Float) -> Int,
    itemKey: (T) -> Any,
    topPadding: Dp = catalogTopPadding(),
    showsFloatingBar: Boolean = true,
    gridKey: Any? = null,
    /** iOS `CatalogListQuickBar`, pinned above the grid (or [listBody]) so it always shows. */
    showsQuickBar: Boolean = true,
    /** Replaces the grid when set (Images 1/row feed); gets the content top padding. */
    listBody: (@Composable (topPadding: Dp) -> Unit)? = null,
    item: @Composable (index: Int, item: T) -> Unit,
) {
    val list = controller.list
    val p = Theme.palette
    val hasServer = ServerConfigManager.activeConfig != null
    val showBar = showsFloatingBar && hasServer && !(list.items.isEmpty() && list.error != null)
    // All slots → right-pinned icons in the Home tab strip.
    val token = remember { Any() }
    val published = if (showBar) slots else null
    // Home breadcrumb: sort menu and settings button move from the quick bar into the strip.
    val inBreadcrumb = LocalHomeBreadcrumb.current && showsQuickBar
    val publishedController = if (inBreadcrumb && hasServer) controller else null
    SideEffect { CatalogTopActions.owner = token; CatalogTopActions.slots = published; CatalogTopActions.controller = publishedController }
    DisposableEffect(token) {
        onDispose {
            if (CatalogTopActions.owner === token) {
                CatalogTopActions.owner = null; CatalogTopActions.slots = null; CatalogTopActions.controller = null
            }
        }
    }
    Box(Modifier.fillMaxSize().background(p.background)) {
        when {
            !hasServer -> ConnectionErrorState { controller.refresh() }
            // iOS: the quick bar stays above the loading state (a sort / filter change refetches)
            // and above the empty state while filters are active, so it never jumps away.
            list.items.isEmpty() && (list.isLoading || !list.loadedOnce) ->
                if (showsQuickBar) QuickBarAbove(controller, topPadding) { StandardLoading(texts.loading) }
                else StandardLoading(texts.loading)
            list.items.isEmpty() && list.error != null -> ConnectionErrorState { controller.refresh() }
            list.items.isEmpty() ->
                if (showsQuickBar && controller.isFilterActive) QuickBarAbove(controller, topPadding) {
                    StatusPlaceholder(texts.emptyIcon, texts.emptyTitle, texts.emptyButton, { controller.refresh() })
                } else StatusPlaceholder(texts.emptyIcon, texts.emptyTitle, texts.emptyButton, { controller.refresh() })
            // The bar sits above the list, not in it: like iOS it stays put while the list scrolls
            // and after coming back from a detail page.
            else -> QuickBarAbove(controller, topPadding, shown = showsQuickBar) { gridTop ->
            PullToRefreshBox(isRefreshing = false, onRefresh = { controller.refresh() }, modifier = Modifier.fillMaxSize()) {
                if (listBody != null) listBody(gridTop) else BoxWithConstraints(Modifier.fillMaxSize()) {
                    val count = columns((maxWidth - 32.dp).value)
                    androidx.compose.runtime.key(gridKey) {
                        LazyVerticalGrid(
                            columns = GridCells.Fixed(count),
                            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = gridTop, bottom = bottomBarContentPadding()),
                            verticalArrangement = Arrangement.spacedBy(CatalogGridGutter),
                            horizontalArrangement = Arrangement.spacedBy(CatalogGridGutter),
                            modifier = Modifier.fillMaxSize(),
                        ) {
                            if (controller.search.isNotEmpty()) item(span = { GridItemSpan(maxLineSpan) }) {
                                Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                                    SearchClearChip(controller.search, { controller.search = "" })
                                }
                            }
                            uniqueItemsIndexed(list.items, { itemKey(it).toString() }) { index, value ->
                                LaunchedEffect(index) { list.onItemShown(index) }
                                item(index, value)
                            }
                            loadingFooter(list.isLoading)
                            if (list.error != null && !list.isLoading) item(key = "load-error", span = { GridItemSpan(maxLineSpan) }) { LoadErrorFooter { list.retry() } }
                        }
                    }
                }
            }
            }
        }
    }
}

/** Quick bar pinned below the floating chrome, above a list or a loading / empty state. */
@Composable
private fun QuickBarAbove(controller: CatalogController<*>, topPadding: Dp, content: @Composable () -> Unit) =
    QuickBarAbove(controller, topPadding, shown = true) { content() }

/** [content] gets the top padding it still needs: none under the bar, the chrome's without it. */
@Composable
private fun QuickBarAbove(controller: CatalogController<*>, topPadding: Dp, shown: Boolean, content: @Composable (topPadding: Dp) -> Unit) {
    if (!shown) return content(topPadding)
    // Home breadcrumb: sort and settings sit in the strip, so only the active-filter chips stay here.
    val chipsOnly = LocalHomeBreadcrumb.current
    if (chipsOnly && controller.activePresetName == null && controller.criteria.isEmpty) return content(topPadding)
    Column(Modifier.fillMaxSize().padding(top = topPadding)) {
        CatalogListQuickBar(controller, Modifier.padding(bottom = de.letzgo.stashy.ui.tools.ToolsTokens.menuBottomPadding), chipsOnly = chipsOnly)
        Box(Modifier.fillMaxWidth().weight(1f)) { content(0.dp) }
    }
}

/** Below a list whose next page or reload failed: what is shown stays, "Retry" repeats the request. */
@Composable
fun LoadErrorFooter(message: String = tr(R.string.server_not_reachable), onRetry: () -> Unit) {
    Row(
        Modifier.fillMaxWidth().padding(vertical = 12.dp),
        horizontalArrangement = Arrangement.spacedBy(12.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(message, Modifier.weight(1f, fill = false), style = NativeType.bodyMedium, color = Theme.palette.secondaryText)
        de.letzgo.stashy.ui.NativeTonalButton(tr(R.string.action_retry), leading = SF.arrowClockwise, onClick = onRetry)
    }
}

private fun LazyGridScope.loadingFooter(isLoading: Boolean) {
    if (isLoading) item(span = { GridItemSpan(maxLineSpan) }) {
        Box(Modifier.fillMaxWidth().padding(16.dp), Alignment.Center) { CircularProgressIndicator(color = Theme.palette.secondaryText) }
    }
}

/**
 * The filter & sort button of lists without the quick bar (director / shared scenes / "Appears
 * with" detail lists — iOS: `slider.horizontal.3`). Catalog roots open the
 * sheet from the quick bar's pinned settings button instead.
 */
fun filterSortSlot(controller: CatalogController<*>) =
    CatalogChromeSlot(SF.sliderHorizontal3, controller.isFilterActive, tr(R.string.action_filter_and_sort)) { controller.isSheetPresented = true }
