package de.letzgo.stashy.ui.home


import de.letzgo.stashy.data.displayTitle
import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.bottomBarContentPadding
import de.letzgo.stashy.ui.cappedFontScale
import de.letzgo.stashy.ui.scaledIconSize
import androidx.compose.ui.text.style.TextOverflow
import android.os.Build
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.snapping.rememberSnapFlingBehavior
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
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.derivedStateOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.blur
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.clipToBounds
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.layout.layout
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import coil3.compose.AsyncImage
import de.letzgo.stashy.data.AppTab
import de.letzgo.stashy.data.FilterMode
import de.letzgo.stashy.data.resolvedSort
import de.letzgo.stashy.data.CatalogCardBadge
import de.letzgo.stashy.data.SortCatalog
import de.letzgo.stashy.data.SortOption
import de.letzgo.stashy.data.HomeChannelSourceKind
import de.letzgo.stashy.data.HomeRowConfig
import de.letzgo.stashy.data.HomeRowType
import de.letzgo.stashy.data.SavedFiltersStore
import de.letzgo.stashy.data.ServerConfigManager
import de.letzgo.stashy.data.StashStatistics
import de.letzgo.stashy.data.StashyPlus
import de.letzgo.stashy.data.TabManager
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.CatalogTab
import de.letzgo.stashy.ui.NativeButton
import de.letzgo.stashy.ui.NativeCard
import de.letzgo.stashy.ui.NativeCardShape
import de.letzgo.stashy.ui.NativeType
import de.letzgo.stashy.ui.nativeAccent
import de.letzgo.stashy.ui.onNativeAccent
import androidx.compose.material.icons.outlined.Layers
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.TextButton
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.IconButton
import de.letzgo.stashy.data.Scene
import androidx.compose.ui.graphics.compositeOver
import de.letzgo.stashy.ui.MainTab
import de.letzgo.stashy.ui.Nav
import de.letzgo.stashy.ui.catalog.ConnectionErrorState
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.SFS
import de.letzgo.stashy.ui.StashyColors
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.Tokens
import de.letzgo.stashy.ui.catalog.catalogTopPadding
import de.letzgo.stashy.ui.components.GalleryCard
import de.letzgo.stashy.ui.cardShadow
import de.letzgo.stashy.ui.noRippleClickable
import java.text.NumberFormat

/** iOS `homeSquareCardSide` — Channels and Statistics tiles. */
internal val HomeSquareCardSide = 125.dp

/** iOS `homeHeroCardWidth`: 80 % of the width on a portrait phone, else 280 pt. */
@Composable
internal fun homeHeroCardWidth(): Dp {
    val c = LocalConfiguration.current
    val portraitPhone = c.screenHeightDp > c.screenWidthDp && c.smallestScreenWidthDp < 600
    return if (portraitPhone) (c.screenWidthDp * 0.8f).dp else 280.dp
}

/** iOS `homeCardWidth(for:isLarge:)`. */
@Composable
internal fun homeCardWidth(config: HomeRowConfig, isLarge: Boolean): Dp = when {
    isLarge -> homeHeroCardWidth()
    config.contentMode == FilterMode.Performers -> 125.dp * 2 / 3
    config.contentMode == FilterMode.Galleries -> 125.dp
    config.type == HomeRowType.Channels -> HomeSquareCardSide
    else -> 125.dp * 16 / 9
}

/** iOS `homeCardHeight(for:isLarge:)` (as the cards actually render). */
@Composable
internal fun homeCardHeight(config: HomeRowConfig, isLarge: Boolean): Dp {
    val w = homeCardWidth(config, isLarge)
    return when {
        config.contentMode == FilterMode.Galleries -> 125.dp
        config.type == HomeRowType.Channels -> w
        config.contentMode == FilterMode.Performers -> if (isLarge) w * 9 / 16 else w * 3 / 2
        isLarge -> w * 9 / 16
        else -> 125.dp
    }
}

/** Catalog sub-tab for a stats tile / row header. */
internal fun AppTab.catalogTab(): CatalogTab? = when (this) {
    AppTab.Scenes -> CatalogTab.Scenes; AppTab.Images -> CatalogTab.Images; AppTab.Galleries -> CatalogTab.Galleries
    AppTab.Performers -> CatalogTab.Performers; AppTab.Studios -> CatalogTab.Studios; AppTab.Tags -> CatalogTab.Tags
    AppTab.Groups -> CatalogTab.Groups; AppTab.Markers -> CatalogTab.Markers
    else -> null
}

/**
 * iOS: `HomeView` — the dashboard rows configured in Settings › Dashboard (`HomeRowsConfig`),
 * scrolling under the floating chip strip and the tab bar; pull to refresh.
 */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun DashboardScreen() {
    val server = ServerConfigManager.activeConfig
    LaunchedEffect(server?.id) {
        DashboardStore.syncServer()
        TabManager.ensureLoaded()
        if (server != null) {
            // Within a session Home keeps what it loaded; pull to refresh reloads.
            if (DashboardStore.statistics == null) DashboardStore.loadStatistics(force = true)
            SavedFiltersStore.load()
        }
    }
    // iOS "DefaultFilterChanged" for the dashboard → reload the scene rows.
    // Runs again whenever the dashboard reappears (Settings is another tab), so the store
    // remembers which change it already handled.
    LaunchedEffect(TabManager.defaultFilterChanged) { DashboardStore.onDefaultFilterChanged(TabManager.defaultFilterChanged) }
    when {
        server == null -> ConnectionErrorState {}
        DashboardStore.statistics == null && DashboardStore.errorMessage != null -> ConnectionErrorState { DashboardStore.loadStatistics(force = true) }
        else -> DashboardContent()
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DashboardContent() {
    var refreshing by remember { mutableStateOf(false) }
    // The spinner stays until the statistics and a new For You list are in.
    val forYouRefreshing = de.letzgo.stashy.data.tools.SceneRecommendations.isRefreshing
    LaunchedEffect(DashboardStore.isLoadingStatistics, forYouRefreshing) {
        if (!DashboardStore.isLoadingStatistics && !forYouRefreshing) refreshing = false
    }
    // stashy+ rows drop out while locked; For You also needs Tag Suggestions or Similar Scenes.
    val activeRows = TabManager.homeRows.filter {
        it.isEnabled && (!it.type.requiresStashyPlus || StashyPlus.isUnlocked) &&
            (it.type != HomeRowType.Recommendations || de.letzgo.stashy.data.tools.SceneRecommendations.isFeatureOn) &&
            // Nothing forgotten is good news: the row is left out, not shown with a message.
            (it.type != HomeRowType.ForgottenFavorites ||
                (de.letzgo.stashy.data.tools.ForgottenFavorites.isFeatureOn && !de.letzgo.stashy.data.tools.ForgottenFavorites.isEmptyAndReady))
    }
    val firstRowId = activeRows.firstOrNull()?.id
    // For You is a scene row too and takes the hero when it comes first.
    val firstSceneRowId = activeRows.firstOrNull {
        it.type != HomeRowType.Statistics &&
            (!it.type.requiresStashyPlus || it.type == HomeRowType.Recommendations || it.type == HomeRowType.ForgottenFavorites)
    }?.id
    HomeHeroPreviewHost(hasHero = firstRowId != null && firstRowId == firstSceneRowId)

    PullToRefreshBox(refreshing, onRefresh = {
        refreshing = true
        de.letzgo.stashy.data.tools.SceneRecommendations.rebuild()
        de.letzgo.stashy.data.tools.ForgottenFavorites.rebuild()
        DashboardStore.refreshAll()
    }, Modifier.fillMaxSize()) {
        LazyColumn(
            Modifier.fillMaxSize(),
            contentPadding = PaddingValues(top = catalogTopPadding() - 16.dp, bottom = bottomBarContentPadding()),
            verticalArrangement = Arrangement.spacedBy(20.dp),
        ) {
            items(activeRows, key = { it.id }) { row ->
                val isFirst = row.id == firstRowId
                when (row.type) {
                    HomeRowType.Statistics -> StatisticsRow(isFirst)
                    HomeRowType.Channels -> ChannelsRow(row, isFirst)
                    HomeRowType.Recommendations -> RecommendationsRow(row, isLarge = row.id == firstSceneRowId, isFirst = isFirst)
                    HomeRowType.ForgottenFavorites -> ForgottenFavoritesRow(row, isLarge = row.id == firstSceneRowId, isFirst = isFirst)
                    else -> HomeRow(row, isLarge = row.id == firstSceneRowId, isFirst = isFirst)
                }
            }
        }
    }
}

/**
 * iOS: `HomeRowView` — header opening the catalog, horizontal row of cards.
 * Android look: Material section header (titleLarge + "See all" text button) and a horizontally
 * scrolling row with 16 dp margins and 8 dp gaps; the hero row (first scene row) snaps and uses
 * the large 28 dp carousel item shape. (The `material3.carousel` composables of material3 1.3.1
 * expose neither the current item — needed for the hero backdrop — nor item keys, so the row
 * stays a `LazyRow` styled like the Material uncontained carousel.)
 */
@Composable
private fun HomeRow(config: HomeRowConfig, isLarge: Boolean, isFirst: Boolean) {
    val p = Theme.palette
    val state = DashboardStore.row(config)
    val isCustom = config.type == HomeRowType.CustomFilter
    val savedFilter = config.filterId?.let { SavedFiltersStore.byId[it] }
    LaunchedEffect(config.storeKey, ServerConfigManager.activeConfig?.id, SavedFiltersStore.loadedOnce, savedFilter, state.lastLoadedAt == null) { DashboardStore.loadRowIfNeeded(config) }
    val listState = rememberLazyListState()
    val focusedIndex by remember { derivedStateOf { listState.firstVisibleItemIndex + if (listState.firstVisibleItemScrollOffset > 200) 1 else 0 } }
    val w = homeCardWidth(config, isLarge)
    val h = homeCardHeight(config, isLarge)
    val showsHero = isLarge && isFirst && TabManager.showDashboardHeroBackground
    // Last Played skips the scenes hidden locally (LastPlayedHidden), live.
    val mode = config.contentMode
    // Custom rows: the sort the row is in, for the cards' badge and "See all".
    val customSort = if (isCustom && mode != null) savedFilter?.resolvedSort(mode) ?: SortCatalog.option(mode, config.sortRaw) else null
    val isLastPlayed = config.type == HomeRowType.LastPlayed
    val scenes = if (isLastPlayed) state.scenes.filterNot { de.letzgo.stashy.data.LastPlayedHidden.isHidden(it.id, it.lastPlayedAt) }.take(10) else state.scenes

    Box {
        if (showsHero) {
            val focused = scenes.getOrNull(focusedIndex) ?: scenes.firstOrNull()
            HeroBackdrop(focused?.thumbnailURL ?: state.performers.getOrNull(focusedIndex)?.imageURL, Modifier.matchParentSize())
        }
        val heroSceneId = heroAutoplaySceneId(isLarge && isFirst, scenes, focusedIndex)
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            DashboardSectionHeader(
                config.displayTitle, Modifier.padding(top = if (isFirst) 12.dp else 0.dp),
                onHero = showsHero, onSeeAll = { if (isCustom) openCustomRow(config, customSort) else openCatalogCategory(config.type) },
            )
            when {
                state.isEmpty && state.isLoading -> LazyRow(contentPadding = PaddingValues(horizontal = RowMargin), horizontalArrangement = Arrangement.spacedBy(RowGap)) {
                    items(5) {
                        Box(Modifier.size(w, h).background(p.secondaryBackground, dashboardCardShape(isLarge)), contentAlignment = Alignment.Center) {
                            CircularProgressIndicator(Modifier.size(20.dp), color = p.secondaryText, strokeWidth = 2.dp)
                        }
                    }
                }
                state.isEmpty || (isLastPlayed && scenes.isEmpty()) -> Text(if (state.missingFilter) tr(R.string.action_filter_not_found) else tr(R.string.empty_content_found), style = NativeType.bodyMedium, color = p.secondaryText, modifier = Modifier.padding(horizontal = RowMargin))
                else -> LazyRow(
                    state = listState, flingBehavior = rememberSnapFlingBehavior(listState),
                    contentPadding = PaddingValues(horizontal = RowMargin), horizontalArrangement = Arrangement.spacedBy(RowGap),
                ) {
                    when {
                        mode == FilterMode.Performers -> {
                            val list = if (config.type == HomeRowType.PerformersHighestOCount) state.performers.sortedByDescending { it.oCounter ?: 0 }.take(10) else state.performers
                            val badge = when (config.type) {
                                HomeRowType.PerformersHighestOCount -> PerformerBadge.OCount
                                HomeRowType.PerformersHighestRating -> PerformerBadge.Rating
                                else -> PerformerBadge.forSort(customSort)
                            }
                            items(list, key = { it.id }) { DashboardPerformerCard(it, badge, w, h, isLarge = isLarge, onClick = { DetailLinks.performer(it) }) }
                        }
                        // iOS `HomeStudioCardView`: the Studios list's card at the row's width.
                        mode == FilterMode.Studios -> items(state.studios, key = { it.id }) { de.letzgo.stashy.ui.components.StudioCard(it, Modifier.width(w), badge = customSort?.let(CatalogCardBadge::forSort) ?: CatalogCardBadge.Scenes, onClick = { DetailLinks.studio(it) }) }
                        mode == FilterMode.Galleries -> items(state.galleries, key = { it.id }) { (if (isLarge) w else 125.dp).let { gw -> GalleryCard(it, Modifier.size(gw, 125.dp), aspectRatio = gw / 125.dp, shape = dashboardCardShape(isLarge), onClick = { DetailLinks.gallery(it) }) } }
                        isLastPlayed -> items(scenes, key = { it.id }) { scene ->
                            Column(Modifier.width(w), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                DashboardSceneCard(scene, isLarge, w, h, autoplaysPreview = scene.id == heroSceneId, onClick = { DetailLinks.scene(scene) })
                                LastPlayedLine(scene, onHero = showsHero)
                            }
                        }
                        else -> items(state.scenes, key = { it.id }) { DashboardSceneCard(it, isLarge, w, h, autoplaysPreview = it.id == heroSceneId, onClick = { DetailLinks.scene(it) }) }
                    }
                }
            }
        }
    }
}

/** Outer margin and gap of the dashboard rows (Material carousel spacing). */
private val RowMargin = 16.dp
private val RowGap = 8.dp

/**
 * Material section header of a dashboard row: titleLarge, trailing "See all" text button when the
 * row links to a catalog (iOS: tappable "Title ›"). [onHero] = white over the hero backdrop.
 */
@Composable
private fun DashboardSectionHeader(title: String, modifier: Modifier = Modifier, onHero: Boolean = false, onSeeAll: (() -> Unit)? = null) {
    val p = Theme.palette
    Row(
        modifier.fillMaxWidth().heightIn(min = 48.dp).padding(start = RowMargin, end = if (onSeeAll != null) 4.dp else RowMargin),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            title, Modifier.weight(1f), style = NativeType.titleLarge, color = if (onHero) Color.White else p.text,
            maxLines = 1, overflow = androidx.compose.ui.text.style.TextOverflow.Ellipsis,
        )
        if (onSeeAll != null) TextButton(onClick = onSeeAll) {
            Text(tr(R.string.see_all), style = NativeType.labelLarge, color = if (onHero) Color.White else nativeAccent())
        }
    }
}

/** iOS `openCustomFilterRow()` — the kind's list with the row's saved filter and its sort. */
private fun openCustomRow(config: HomeRowConfig, sort: SortOption?) {
    val tab = when (config.contentMode) {
        FilterMode.Performers -> CatalogTab.Performers
        FilterMode.Studios -> CatalogTab.Studios
        FilterMode.Galleries -> CatalogTab.Galleries
        else -> CatalogTab.Scenes
    }
    Nav.openCatalog(tab, sort = sort?.raw, filterId = config.filterId)
}

/** iOS `openCatalogCategory()` — switch the Home sub-tab with the row's sort. */
private fun openCatalogCategory(type: HomeRowType) {
    when (type) {
        HomeRowType.NewPerformers -> Nav.openCatalog(CatalogTab.Performers, sort = "createdAtDesc")
        HomeRowType.PerformersHighestSceneCount -> Nav.openCatalog(CatalogTab.Performers, sort = "sceneCountDesc")
        HomeRowType.PerformersHighestOCount -> Nav.openCatalog(CatalogTab.Performers, sort = "oCountDesc")
        HomeRowType.PerformersHighestRating -> Nav.openCatalog(CatalogTab.Performers, sort = "ratingDesc")
        HomeRowType.NewStudios -> Nav.openCatalog(CatalogTab.Studios, sort = "createdAtDesc")
        HomeRowType.StudiosHighestSceneCount -> Nav.openCatalog(CatalogTab.Studios, sort = "sceneCountDesc")
        HomeRowType.NewGalleries -> Nav.openCatalog(CatalogTab.Galleries, sort = "createdAtDesc")
        HomeRowType.RecentlyUpdatedGalleries -> Nav.openCatalog(CatalogTab.Galleries, sort = "updatedAtDesc")
        HomeRowType.GalleriesHighestImageCount -> Nav.openCatalog(CatalogTab.Galleries, sort = "imageCountDesc")
        else -> Nav.openCatalog(CatalogTab.Scenes, sort = when (type) {
            HomeRowType.LastPlayed -> "lastPlayedAtDesc"
            HomeRowType.LastAdded3Min -> "createdAtDesc"
            HomeRowType.Newest3Min -> "dateDesc"
            HomeRowType.MostViewed3Min -> "playCountDesc"
            HomeRowType.TopCounter3Min -> "oCounterDesc"
            HomeRowType.TopRating3Min -> "ratingDesc"
            HomeRowType.Random -> "random"
            else -> null
        })
    }
}

/**
 * iOS `HomeDashboardHeroBackdrop` — the focused hero thumbnail, scaled 1.3 and blurred, behind
 * the first row and extended up under the status bar (500 pt) and 12 pt below the row.
 */
@Composable
private fun HeroBackdrop(url: String?, modifier: Modifier) {
    Box(
        modifier.layout { m, c ->
            val extraTop = 500.dp.roundToPx()
            val extraBottom = 12.dp.roundToPx()
            val placeable = m.measure(Constraints.fixed(c.maxWidth, c.maxHeight + extraTop + extraBottom))
            layout(c.maxWidth, c.maxHeight) { placeable.place(0, -extraTop) }
        }.clipToBounds(),
    ) {
        Crossfade(url, animationSpec = tween(500), label = "hero") { u ->
            if (u != null) {
                val canBlur = Build.VERSION.SDK_INT >= 31
                AsyncImage(
                    u, null, contentScale = ContentScale.Crop,
                    modifier = Modifier.fillMaxSize().graphicsLayer { scaleX = 1.3f; scaleY = 1.3f; alpha = if (canBlur) 1f else 0.45f }.blur(40.dp),
                )
            }
        }
    }
}

// MARK: - Statistics (iOS `HomeStatisticsRowView`)

private data class StatItem(val tab: AppTab, val title: String, val value: Int, val icon: ImageVector, val color: Color)

private fun statItems(stats: StashStatistics): List<StatItem> {
    val colored = TabManager.useColoredStatistics
    fun c(color: Color) = if (colored) color else Appearance.tint
    val order = setOf(AppTab.Scenes, AppTab.Galleries, AppTab.Images, AppTab.Performers, AppTab.Studios, AppTab.Tags, AppTab.Groups, AppTab.Markers)
    return TabManager.tabs.filter { it.id in order && it.isVisible }.sortedBy { it.sortOrder }.mapNotNull { t ->
        when (t.id) {
            AppTab.Scenes -> StatItem(t.id, tr(R.string.scenes), stats.sceneCount, SF.film, c(StashyColors.systemBlue))
            AppTab.Galleries -> StatItem(t.id, tr(R.string.galleries), stats.galleryCount, SF.photoStack, c(StashyColors.systemGreen))
            AppTab.Images -> StatItem(t.id, tr(R.string.images), stats.imageCount, SF.photo, c(StashyColors.systemTeal))
            AppTab.Performers -> StatItem(t.id, tr(R.string.performers), stats.performerCount, SF.person2, c(StashyColors.systemPurple))
            AppTab.Studios -> StatItem(t.id, tr(R.string.studios), stats.studioCount, SF.building2, c(StashyColors.systemOrange))
            AppTab.Tags -> StatItem(t.id, tr(R.string.tags), stats.tagCount, SF.tag, c(StashyColors.systemPink))
            AppTab.Groups -> StatItem(t.id, tr(R.string.groups), stats.groupCount, SF.rectangleStackFill, c(Color(0.1f, 0.7f, 0.9f)))
            AppTab.Markers -> StatItem(t.id, tr(R.string.markers), stats.sceneMarkerCount ?: 0, SF.bookmarkFill, c(StashyColors.systemRed))
            else -> null
        }
    }
}

private fun formatStat(n: Int): String = NumberFormat.getIntegerInstance().format(n)

@Composable
private fun StatisticsRow(isFirst: Boolean) {
    val p = Theme.palette
    val stats = DashboardStore.statistics
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        DashboardSectionHeader(tr(R.string.statistics), Modifier.padding(top = if (isFirst) 12.dp else 0.dp))
        when {
            stats != null -> {
                val items = statItems(stats)
                if (TabManager.useCompactStatistics) {
                    Column(Modifier.padding(horizontal = RowMargin), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        items.chunked(2).forEach { pair ->
                            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                pair.forEach { CompactStatRow(it, Modifier.weight(1f)) }
                                if (pair.size == 1) Spacer(Modifier.weight(1f))
                            }
                        }
                    }
                } else LazyRow(contentPadding = PaddingValues(horizontal = RowMargin), horizontalArrangement = Arrangement.spacedBy(RowGap)) {
                    items(items, key = { it.tab }) { StatCard(it) }
                }
            }
            DashboardStore.isLoadingStatistics || DashboardStore.errorMessage == null -> LazyRow(contentPadding = PaddingValues(horizontal = RowMargin), horizontalArrangement = Arrangement.spacedBy(RowGap)) {
                items(6) { Box(Modifier.size(HomeSquareCardSide * cappedFontScale(1.6f)).background(p.secondaryBackground, NativeCardShape)) }
            }
            else -> Row(Modifier.padding(horizontal = RowMargin), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                Icon(SF.exclamationTriangle, null, tint = p.secondaryText, modifier = Modifier.size(16.dp))
                Text(tr(R.string.stats_unavailable), style = NativeType.bodyMedium, color = p.secondaryText)
            }
        }
    }
}

/** Tonal container of a statistics tile: the stat colour, subtle, over the card surface. */
@Composable
private fun statContainer(color: Color): Color = color.copy(alpha = if (Theme.palette.isDark) 0.22f else 0.14f).compositeOver(Theme.palette.secondaryBackground)

/**
 * iOS `StatCard` — 125 pt square with icon / value / title. Android look: Material filled card in a
 * tonal version of the stat colour (icon in the full colour), ripple, opens the catalog.
 */
@Composable
private fun StatCard(item: StatItem) {
    val p = Theme.palette
    // Square grows with the font scale (capped 1.6×) so value + title keep fitting on one line each.
    NativeCard(
        Modifier.size(HomeSquareCardSide * cappedFontScale(1.6f)), container = statContainer(item.color), elevation = 0.dp,
        onClick = { item.tab.catalogTab()?.let { Nav.openCatalog(it) } },
    ) {
        Column(
            Modifier.fillMaxSize().padding(horizontal = 12.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.SpaceBetween,
        ) {
            Icon(item.icon, null, tint = item.color, modifier = Modifier.size(scaledIconSize(28.dp, maxScale = 1.4f)))
            Column {
                Text(formatStat(item.value), style = NativeType.titleLarge, color = p.text, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(item.title, style = NativeType.labelMedium, color = p.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
        }
    }
}

/** iOS `compactStatRow` — row in a 2-column grid (48 dp Material touch height, tonal fill). */
@Composable
private fun CompactStatRow(item: StatItem, modifier: Modifier) {
    val p = Theme.palette
    // Min 48 dp (not fixed): the row grows with the font scale instead of clipping its text.
    NativeCard(
        modifier, container = statContainer(item.color), elevation = 0.dp,
        onClick = { item.tab.catalogTab()?.let { Nav.openCatalog(it) } },
    ) {
        Row(
            Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(item.icon, null, tint = item.color, modifier = Modifier.size(scaledIconSize(20.dp, maxScale = 1.4f)))
            Text(item.title, style = NativeType.labelLarge, color = p.text, maxLines = 2, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f))
            Text(formatStat(item.value), style = NativeType.titleSmall, color = p.text, maxLines = 1)
        }
    }
}

// MARK: - Channels (iOS `HomeChannelsRowView`, stashy+)

@Composable
private fun ChannelsRow(config: HomeRowConfig, isFirst: Boolean) {
    val p = Theme.palette
    LaunchedEffect(Unit) { SavedFiltersStore.load() }
    LaunchedEffect(SavedFiltersStore.version) { TabManager.syncHomeChannelItems(SavedFiltersStore.byId.values.toList()) }
    val channels = TabManager.homeChannelItems.filter { it.isEnabled }.sortedBy { it.sortOrder }.mapNotNull { item ->
        val filter = SavedFiltersStore.byId[item.filterId] ?: return@mapNotNull null
        when (item.destination) {
            HomeChannelSourceKind.Scenes -> FeedsChannelRequest(filter, HomeChannelDestination.Scenes, filter.resolvedSort(FilterMode.Scenes)?.raw ?: "dateDesc")
            HomeChannelSourceKind.Clips -> FeedsChannelRequest(filter, HomeChannelDestination.Clips, filter.resolvedSort(FilterMode.Images)?.raw ?: "dateDesc")
        }
    }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        DashboardSectionHeader(config.displayTitle, Modifier.padding(top = if (isFirst) 12.dp else 0.dp))
        if (channels.isEmpty()) {
            val msg = when {
                SavedFiltersStore.isLoading -> tr(R.string.loading_channels)
                TabManager.homeChannelItems.isEmpty() -> tr(R.string.empty_saved_scene_or_image_filters)
                else -> tr(R.string.empty_channels_enabled)
            }
            Text(msg, style = NativeType.bodyMedium, color = p.secondaryText, modifier = Modifier.padding(horizontal = RowMargin))
        } else LazyRow(contentPadding = PaddingValues(horizontal = RowMargin), horizontalArrangement = Arrangement.spacedBy(RowGap)) {
            items(channels, key = { "${it.destination}.${it.filter.id}" }) { ch ->
                ChannelCard(ch) { FeedsChannelLink.open(ch) }
            }
        }
    }
}

/** iOS `HomeChannelCardView` — category logo on the card surface, badge, title (Material card). */
@Composable
private fun ChannelCard(channel: FeedsChannelRequest, onClick: () -> Unit) {
    val p = Theme.palette
    val side = HomeSquareCardSide
    val icon = if (channel.destination == HomeChannelDestination.Scenes) SF.film else SFS.playRectOnRectFill
    NativeCard(Modifier.size(side), onClick = onClick) {
        Icon(icon, null, tint = nativeAccent(), modifier = Modifier.align(Alignment.Center).padding(bottom = side * 0.12f).size(side * 0.34f))
        Row(
            Modifier.align(Alignment.TopEnd).padding(8.dp).background(p.background, de.letzgo.stashy.ui.NativeLabelShape).padding(horizontal = 6.dp, vertical = 2.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Icon(icon, null, tint = nativeAccent(), modifier = Modifier.size(12.dp))
            Text(channel.destination.label, style = NativeType.labelSmall, color = p.secondaryText)
        }
        Text(
            channel.filter.name, style = NativeType.labelLarge, color = p.text, maxLines = 2,
            modifier = Modifier.align(Alignment.BottomStart).padding(10.dp),
        )
    }
}

/**
 * iOS: `HomeRecommendationsRowView` (stashy+) — For You picks from [SceneRecommendations], each
 * card with the reason it was picked below it; the header's tune button opens the settings.
 */
@Composable
private fun RecommendationsRow(config: HomeRowConfig, isLarge: Boolean, isFirst: Boolean) {
    val p = Theme.palette
    val engine = de.letzgo.stashy.data.tools.SceneRecommendations
    LaunchedEffect(ServerConfigManager.activeConfig?.id) { engine.refreshIfNeeded() }
    val w = homeCardWidth(config, isLarge)
    val h = homeCardHeight(config, isLarge)
    val showsHero = isLarge && isFirst && TabManager.showDashboardHeroBackground
    val listState = rememberLazyListState()
    val focusedIndex by remember { derivedStateOf { listState.firstVisibleItemIndex + if (listState.firstVisibleItemScrollOffset > 200) 1 else 0 } }

    val heroSceneId = heroAutoplaySceneId(isLarge && isFirst, engine.homeItems.map { it.scene }, focusedIndex)

    Box {
    if (showsHero) {
        val items = engine.homeItems
        HeroBackdrop((items.getOrNull(focusedIndex) ?: items.firstOrNull())?.scene?.thumbnailURL, Modifier.matchParentSize())
    }
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        // Like every scene row: "See all" opens Scenes, here sorted For You.
        DashboardSectionHeader(
            config.displayTitle, Modifier.padding(top = if (isFirst) 12.dp else 0.dp),
            onHero = showsHero, onSeeAll = { Nav.openCatalog(CatalogTab.Scenes, sort = "forYou") },
        )
        val items = engine.homeItems
        val message = when {
            items.isNotEmpty() -> null
            engine.state == de.letzgo.stashy.data.tools.RecommendationState.NoHistory -> tr(R.string.hint_watch_few_scenes_and_stashy)
            engine.state == de.letzgo.stashy.data.tools.RecommendationState.Failed -> engine.failure
            engine.state == de.letzgo.stashy.data.tools.RecommendationState.Ready -> tr(R.string.hint_nothing_new_matches_your_taste)
            else -> null
        }
        when {
            items.isEmpty() && message == null -> LazyRow(contentPadding = PaddingValues(horizontal = RowMargin), horizontalArrangement = Arrangement.spacedBy(RowGap), userScrollEnabled = false) {
                items(4) {
                    Box(Modifier.size(w, h).background(p.secondaryBackground, dashboardCardShape(isLarge)), contentAlignment = Alignment.Center) {
                        CircularProgressIndicator(Modifier.size(20.dp), color = p.secondaryText, strokeWidth = 2.dp)
                    }
                }
            }
            items.isEmpty() -> Text(message.orEmpty(), style = NativeType.bodyMedium, color = p.secondaryText, modifier = Modifier.padding(horizontal = RowMargin))
            else -> {
                LazyRow(
                    state = listState, flingBehavior = rememberSnapFlingBehavior(listState),
                    contentPadding = PaddingValues(horizontal = RowMargin), horizontalArrangement = Arrangement.spacedBy(RowGap),
                ) {
                    items(items, key = { it.id }) { item ->
                        Column(Modifier.width(w), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            DashboardSceneCard(item.scene, isLarge, w, h, autoplaysPreview = item.scene.id == heroSceneId, onClick = { DetailLinks.scene(item.scene) })
                            RecommendationReasonLine(item, onHero = showsHero)
                        }
                    }
                }
            }
        }
    }
    }
}

/**
 * iOS: `HomeForgottenFavoritesRowView` (stashy+) — top played / O-Counted scenes not played for
 * a while, each with how long it has been. No "See all": the list exists only here.
 */
@Composable
private fun ForgottenFavoritesRow(config: HomeRowConfig, isLarge: Boolean, isFirst: Boolean) {
    val p = Theme.palette
    val engine = de.letzgo.stashy.data.tools.ForgottenFavorites
    LaunchedEffect(ServerConfigManager.activeConfig?.id) { engine.refreshIfNeeded() }
    LaunchedEffect(de.letzgo.stashy.data.tools.AITagSuggestions.lastBuiltAt) { engine.onIndexBuilt() }
    val w = homeCardWidth(config, isLarge)
    val h = homeCardHeight(config, isLarge)
    val showsHero = isLarge && isFirst && TabManager.showDashboardHeroBackground
    val listState = rememberLazyListState()
    val focusedIndex by remember { derivedStateOf { listState.firstVisibleItemIndex + if (listState.firstVisibleItemScrollOffset > 200) 1 else 0 } }
    val items = engine.items
    val heroSceneId = heroAutoplaySceneId(isLarge && isFirst, items.map { it.scene }, focusedIndex)

    Box {
        if (showsHero) {
            HeroBackdrop((items.getOrNull(focusedIndex) ?: items.firstOrNull())?.scene?.thumbnailURL, Modifier.matchParentSize())
        }
        Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
            DashboardSectionHeader(config.displayTitle, Modifier.padding(top = if (isFirst) 12.dp else 0.dp), onHero = showsHero, onSeeAll = null)
            when {
                engine.state == de.letzgo.stashy.data.tools.ForgottenFavoritesState.Preparing ->
                    Text(de.letzgo.stashy.data.tools.SceneRecommendations.PREPARING_MESSAGE, style = NativeType.bodyMedium, color = p.secondaryText, modifier = Modifier.padding(horizontal = RowMargin))
                items.isEmpty() -> LazyRow(contentPadding = PaddingValues(horizontal = RowMargin), horizontalArrangement = Arrangement.spacedBy(RowGap), userScrollEnabled = false) {
                    items(4) {
                        Box(Modifier.size(w, h).background(p.secondaryBackground, dashboardCardShape(isLarge)), contentAlignment = Alignment.Center) {
                            CircularProgressIndicator(Modifier.size(20.dp), color = p.secondaryText, strokeWidth = 2.dp)
                        }
                    }
                }
                else -> LazyRow(
                    state = listState, flingBehavior = rememberSnapFlingBehavior(listState),
                    contentPadding = PaddingValues(horizontal = RowMargin), horizontalArrangement = Arrangement.spacedBy(RowGap),
                ) {
                    items(items, key = { it.id }) { item ->
                        Column(Modifier.width(w), verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            DashboardSceneCard(item.scene, isLarge, w, h, autoplaysPreview = item.scene.id == heroSceneId, onClick = { DetailLinks.scene(item.scene) })
                            Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), verticalAlignment = Alignment.CenterVertically) {
                                Icon(SF.arrowClockwise, null, tint = nativeAccent(), modifier = Modifier.size(14.dp))
                                Text(
                                    item.label, style = NativeType.labelMedium, color = if (showsHero) Color.White.copy(alpha = 0.8f) else p.secondaryText,
                                    maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.padding(start = 4.dp).weight(1f),
                                )
                            }
                        }
                    }
                }
            }
        }
    }
}

/**
 * Line under a Last Played card, like the For You reason line: clock + relative last-played
 * time on the left, "···" menu on the right (Mark as Finished while there is a resume point,
 * Remove from Last Played = local hide).
 */
@Composable
private fun LastPlayedLine(scene: Scene, onHero: Boolean = false) {
    val p = Theme.palette
    val tint = if (onHero) Color.White.copy(alpha = 0.8f) else p.secondaryText
    val relative = scene.lastPlayedAt?.let(de.letzgo.stashy.data.SceneStamps::parseUpdatedAt)?.let {
        android.text.format.DateUtils.getRelativeTimeSpanString(it, System.currentTimeMillis(), android.text.format.DateUtils.MINUTE_IN_MILLIS).toString()
    }.orEmpty()
    var open by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(SF.clock, null, tint = nativeAccent(), modifier = Modifier.size(14.dp))
        Text(
            relative, style = NativeType.labelMedium, color = tint, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(start = 4.dp).weight(1f),
        )
        Box {
            IconButton({ open = true }, Modifier.size(40.dp, 32.dp)) {
                Icon(SF.ellipsis, tr(R.string.more_options), tint = tint, modifier = Modifier.size(18.dp))
            }
            DropdownMenu(open, { open = false }, containerColor = p.secondaryBackground) {
                val resume = scene.resumeTime ?: 0.0
                if (resume > 0) DropdownMenuItem(
                    text = { Text(tr(R.string.action_mark_as_finished), style = NativeType.bodyLarge, color = p.text) },
                    leadingIcon = { Icon(SF.checkmarkCircle, null, tint = Appearance.tint) },
                    onClick = {
                        open = false
                        de.letzgo.stashy.data.SceneMarkAsFinished.run(scene.id, resume) { de.letzgo.stashy.ui.tools.showToast(tr(R.string.error_mark_as_finished)) }
                    },
                )
                DropdownMenuItem(
                    text = { Text(tr(R.string.action_remove_from_last_played), style = NativeType.bodyLarge, color = p.text) },
                    leadingIcon = { Icon(SF.clock, null, tint = Appearance.tint) },
                    onClick = {
                        open = false
                        de.letzgo.stashy.data.LastPlayedHidden.hide(scene.id)
                    },
                )
            }
        }
    }
}

/** iOS `reasonLine(_:)`: icon, reason, NEW badge for scenes never played. */
@Composable
private fun RecommendationReasonLine(item: de.letzgo.stashy.data.tools.SceneRecommendation, onHero: Boolean = false) {
    val p = Theme.palette
    val icon = when (item.reason) {
        is de.letzgo.stashy.data.tools.RecommendationReason.Performer -> SF.personFill
        is de.letzgo.stashy.data.tools.RecommendationReason.Studio -> SF.building2
        is de.letzgo.stashy.data.tools.RecommendationReason.Tag -> SF.tag
        is de.letzgo.stashy.data.tools.RecommendationReason.RelatedTag -> SF.sparkles
        is de.letzgo.stashy.data.tools.RecommendationReason.SimilarTo -> androidx.compose.material.icons.Icons.Outlined.Layers
        de.letzgo.stashy.data.tools.RecommendationReason.Rediscover -> SF.arrowClockwise
        de.letzgo.stashy.data.tools.RecommendationReason.Favorite -> SF.heartFill
    }
    Row(Modifier.fillMaxWidth().padding(horizontal = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Icon(icon, null, tint = nativeAccent(), modifier = Modifier.size(14.dp))
        Text(
            item.reason.label, style = NativeType.labelMedium, color = if (onHero) Color.White.copy(alpha = 0.8f) else p.secondaryText, maxLines = 1, overflow = TextOverflow.Ellipsis,
            modifier = Modifier.padding(start = 4.dp).weight(1f),
        )
        if (item.isUnwatched) {
            Text(
                tr(R.string.badge_new).uppercase(), style = NativeType.labelSmall, fontWeight = FontWeight.Black, color = onNativeAccent(),
                modifier = Modifier.padding(start = 4.dp).background(nativeAccent(), RoundedCornerShape(50)).padding(horizontal = 5.dp, vertical = 1.dp),
            )
        }
        // The card's own long press is the preview: adjusting lives in this menu.
        de.letzgo.stashy.ui.tools.aitags.RecommendationAdjustButton(item.scene, if (onHero) Color.White.copy(alpha = 0.8f) else p.secondaryText)
    }
}
