package de.letzgo.stashy.tv

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.runtime.remember
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.SnapshotStateList
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.focusRestorer
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.tv.material3.Text
import de.letzgo.stashy.data.AppTab
import de.letzgo.stashy.data.DashboardRepository
import de.letzgo.stashy.data.FilterMapper
import de.letzgo.stashy.data.Gallery
import de.letzgo.stashy.data.HomeRowType
import de.letzgo.stashy.data.LibraryEvent
import de.letzgo.stashy.data.LibraryEvents
import de.letzgo.stashy.data.Performer
import de.letzgo.stashy.data.Studio
import de.letzgo.stashy.data.SavedFiltersStore
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.data.SceneEvent
import de.letzgo.stashy.data.SceneEvents
import de.letzgo.stashy.data.ServerConfigManager
import de.letzgo.stashy.data.StashyPlus
import de.letzgo.stashy.data.TabManager
import de.letzgo.stashy.data.applying
import de.letzgo.stashy.data.filterDict
import de.letzgo.stashy.data.CatalogRepository
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

/** One configurable Home row: its items (one kind per row type) and loading state. */
class TvDashboardRow(val type: HomeRowType) {
    val title: String get() = tr(TvHomeRows.titleRes(type))
    val seeAllSort: String? = TvHomeRows.seeAllSort(type)
    val large: Boolean = type == HomeRowType.LastPlayed
    val scenes: SnapshotStateList<Scene> = mutableStateListOf()
    val performers: SnapshotStateList<Performer> = mutableStateListOf()
    val studios: SnapshotStateList<Studio> = mutableStateListOf()
    val galleries: SnapshotStateList<Gallery> = mutableStateListOf()
    var isLoading by mutableStateOf(true)
    /** A request went out; a row switched on later loads then. */
    var isRequested = false
    val isEmpty: Boolean get() = scenes.isEmpty() && performers.isEmpty() && studios.isEmpty() && galleries.isEmpty()
}

/** iOS: `TVDashboardView` data — the rows chosen in Settings › Home Rows, the stashy+ channels and their previews. */
class TvDashboardModel {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    val focus = TvFocusMemory()
    private val allRows = HomeRowType.entries.filter { TvHomeRows.isAvailable(it) && it != HomeRowType.Channels }.associateWith { TvDashboardRow(it) }

    /** Enabled row types in the user's order; Channels only with stashy+. */
    val shownTypes: List<HomeRowType> get() = TvHomeRows.visible(TabManager.homeRows)
        .filter { it.isEnabled && (it.type != HomeRowType.Channels || StashyPlus.isUnlocked) }.map { it.type }.distinct()
    val rows: List<TvDashboardRow> get() = shownTypes.mapNotNull { allRows[it] }
    fun row(type: HomeRowType): TvDashboardRow? = allRows[type]
    val channelPreviews = mutableStateMapOf<String, List<Scene>>()
    private var loadingPreviews = false
    /** Progress saved while the dashboard was covered: refresh "Continue Watching" on return. */
    var needsContinueRefresh by mutableStateOf(false)
    private var started = false

    init {
        scope.launch {
            SceneEvents.events.collect { event ->
                allRows.values.forEach { row -> row.scenes.applying(event)?.let { row.scenes.clear(); row.scenes.addAll(it) } }
                when (event) {
                    is SceneEvent.ResumeTimeUpdated, is SceneEvent.PlayAdded -> needsContinueRefresh = true
                    is SceneEvent.Updated -> reloadIfShown(HomeRowType.TopRating3Min)
                    else -> {}
                }
            }
        }
    }

    /** Favourite / rating set on a performer's or studio's page (iOS: `PerformerUpdated` / `StudioUpdated`). */
    init {
        scope.launch {
            LibraryEvents.events.collect { event ->
                allRows.values.forEach { row ->
                    when (event) {
                        is LibraryEvent.PerformerPatched -> row.performers.indexOfFirst { it.id == event.id }.takeIf { it >= 0 }?.let { row.performers[it] = event.patch(row.performers[it]) }
                        is LibraryEvent.StudioPatched -> row.studios.indexOfFirst { it.id == event.id }.takeIf { it >= 0 }?.let { row.studios[it] = event.patch(row.studios[it]) }
                        else -> {}
                    }
                }
            }
        }
    }

    val hasValidConfig: Boolean get() = ServerConfigManager.activeConfig?.hasValidConfig == true

    val isAnyLoading: Boolean get() = rows.any { it.isLoading }
    val isEmpty: Boolean get() = rows.all { it.isEmpty }

    /** iOS: `channels` — Recently Released, Recently Added, then the saved scene filters by name. */
    val channels: List<TvChannel> get() {
        if (!StashyPlus.isUnlocked) return emptyList()
        SavedFiltersStore.version
        val filters = SavedFiltersStore.forMode(de.letzgo.stashy.data.FilterMode.Scenes).map { TvChannel.savedFilter(it) }
        return listOf(TvChannel.recentlyReleased, TvChannel.recentlyAdded) + filters
    }

    fun start() {
        if (started) return
        started = true
        load()
    }

    fun load() {
        if (!hasValidConfig) return
        ensureTvHomeRowDefaults()
        scope.launch {
            // The default dashboard filter needs the saved filters first.
            if (TabManager.getDefaultFilterId(AppTab.Dashboard) != null) {
                SavedFiltersStore.load()
                while (SavedFiltersStore.isLoading) kotlinx.coroutines.delay(50)
            }
            rows.forEach { loadRow(it) }
            if (StashyPlus.isUnlocked) {
                SavedFiltersStore.load()
                loadChannelPreviews()
            }
        }
    }

    /** Rows switched on in Settings since the last load. */
    fun loadMissing() {
        if (started) rows.filterNot { it.isRequested }.forEach { loadRow(it) }
    }

    fun refreshContinueWatching() {
        needsContinueRefresh = false
        reloadIfShown(HomeRowType.LastPlayed)
    }

    /** A hidden row is only marked, so it is fresh when it is switched on again. */
    private fun reloadIfShown(type: HomeRowType) {
        val row = allRows[type] ?: return
        if (type in shownTypes) loadRow(row) else row.isRequested = false
    }

    private fun dashboardSceneFilter(): JsonObject? {
        val id = TabManager.getDefaultFilterId(AppTab.Dashboard) ?: return null
        val raw = SavedFiltersStore.byId[id]?.filterDict ?: return null
        return JsonObject(FilterMapper.sanitize(raw).filterKeys { it != "sort" && it != "direction" })
    }

    private fun loadRow(row: TvDashboardRow) {
        if (!hasValidConfig) return
        row.isRequested = true
        row.isLoading = true
        scope.launch {
            runCatching {
                when (row.type) {
                    HomeRowType.NewPerformers, HomeRowType.PerformersHighestSceneCount, HomeRowType.PerformersHighestOCount, HomeRowType.PerformersHighestRating ->
                        row.performers.replace(DashboardRepository.performers(row.type, 15))
                    HomeRowType.NewStudios, HomeRowType.StudiosHighestSceneCount -> row.studios.replace(DashboardRepository.studios(row.type, 15))
                    HomeRowType.NewGalleries, HomeRowType.RecentlyUpdatedGalleries, HomeRowType.GalleriesHighestImageCount ->
                        row.galleries.replace(DashboardRepository.galleries(row.type, 15))
                    else -> row.scenes.replace(DashboardRepository.scenes(row.type, 15, dashboardSceneFilter()))
                }
            }
            row.isLoading = false
        }
    }

    private fun <T> SnapshotStateList<T>.replace(items: List<T>) { clear(); addAll(items) }

    /** Four preview scenes per channel, one channel after another (retry once when empty). */
    fun loadChannelPreviews() {
        if (loadingPreviews) return
        val pending = channels.filter { channelPreviews[it.id] == null }
        if (pending.isEmpty()) return
        loadingPreviews = true
        scope.launch {
            for (channel in pending) {
                var scenes = runCatching { CatalogRepository.find<Scene>(channel.query(), 1, 4).items }.getOrDefault(emptyList())
                if (scenes.isEmpty()) scenes = runCatching { CatalogRepository.find<Scene>(channel.query(), 1, 4).items }.getOrDefault(emptyList())
                channelPreviews[channel.id] = scenes
            }
            loadingPreviews = false
            // Saved filters may have arrived meanwhile.
            if (channels.any { channelPreviews[it.id] == null }) loadChannelPreviews()
        }
    }

    fun dispose() = scope.cancel()
}

/** iOS: `TVDashboardView` — Netflix-style rows. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
fun TvDashboard(model: TvDashboardModel) {
    LaunchedEffect(Unit) { model.start() }
    LaunchedEffect(model.needsContinueRefresh) { if (model.needsContinueRefresh) model.refreshContinueWatching() }
    LaunchedEffect(StashyPlus.isUnlocked) { if (StashyPlus.isUnlocked) model.loadChannelPreviews() }
    LaunchedEffect(SavedFiltersStore.version) { if (StashyPlus.isUnlocked) model.loadChannelPreviews() }
    val types = model.shownTypes
    LaunchedEffect(types) { model.loadMissing() }
    val firstFocus = remember { FocusRequester() }
    // The topmost row with content, once the rows above it are done (a late one must not push it down).
    val firstRow = model.rows.firstOrNull { it.isLoading || !it.isEmpty }?.takeIf { !it.isEmpty }
    Box(Modifier.fillMaxSize().background(TvColors.background)) {
        if (!model.hasValidConfig) {
            TvConnectionError(subtitle = tr(R.string.action_add_server_in_settings)) { model.load() }
            return@Box
        }
        // Rows arrive in any order and the list holds on to the one it shows first: until something
        // was focused it stays at the top, or the first row ends up out of sight without focus.
        val listState = rememberLazyListState()
        val filled = model.rows.filterNot { it.isEmpty }.map { it.type }
        LaunchedEffect(filled) { if (model.focus.lastKey == null) listState.scrollToItem(0) }
        LazyColumn(
            Modifier.fillMaxSize(),
            state = listState,
            contentPadding = PaddingValues(top = pt(16), bottom = pt(140)),
            verticalArrangement = Arrangement.spacedBy(pt(50)),
        ) {
            if (types.isEmpty()) {
                item(key = "allOff") {
                    Column(Modifier.fillMaxWidth(), horizontalAlignment = Alignment.CenterHorizontally) {
                        TvEmpty(TvIcons.stack, tr(R.string.hint_all_home_rows_are_turned), onRetry = null)
                        Text(tr(R.string.hint_turn_rows_on_in_settings), style = TvType.body, color = TvColors.secondary)
                    }
                }
                return@LazyColumn
            }
            if (model.isAnyLoading && model.isEmpty) item(key = "loading") { TvLoading() }
            types.forEachIndexed { index, type ->
                if (type == HomeRowType.Channels) {
                    val channels = model.channels
                    // Not before the rows above it, or they would push it down while it is in use.
                    val ready = types.take(index).all { model.row(it)?.isLoading != true }
                    if (channels.isNotEmpty() && ready) item(key = "channels") { ChannelsRow(model, channels) }
                } else {
                    val row = model.row(type)
                    if (row != null && !row.isEmpty) item(key = type.name) { DashboardRow(model, row, firstFocus.takeIf { firstRow === row }) }
                }
            }
            if (!model.isAnyLoading && model.isEmpty && model.rows.isNotEmpty()) item(key = "empty") {
                TvEmpty(TvIcons.stackFilm, tr(R.string.empty_scenes_to_show_yet), buttonLabel = tr(R.string.action_reload)) { model.load() }
            }
        }
    }
    // Opening focus on the first card of the first row (tvOS starts in the content).
    TvInitialFocus(model.focus, firstFocus, enabled = firstRow != null, name = "dashboard.firstCard")
}

@Composable
private fun RowTitle(title: String) {
    Text(title, Modifier.padding(horizontal = pt(50)), style = TvType.headline.copy(fontWeight = FontWeight.SemiBold), color = Color.White.copy(alpha = 0.6f))
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun ChannelsRow(model: TvDashboardModel, channels: List<TvChannel>) {
    Column {
        RowTitle(tr(R.string.channels))
        LazyRow(Modifier.focusRestorer(), horizontalArrangement = Arrangement.spacedBy(pt(30)), contentPadding = PaddingValues(horizontal = pt(50), vertical = pt(20))) {
            items(channels, key = { it.id }) { channel ->
                Column(Modifier.width(pt(400))) {
                    TvChannelCard(channel, model.channelPreviews[channel.id].orEmpty(), { TvNav.push(TvChannelFeedRoute(channel)) },
                        Modifier.tvFocusMemory(model.focus, channel.id), width = pt(410), height = pt(230))
                    Text(channel.subtitle, Modifier.padding(top = pt(10)), style = TvType.caption, color = TvColors.secondary, maxLines = 1)
                }
            }
        }
    }
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun DashboardRow(model: TvDashboardModel, row: TvDashboardRow, entry: FocusRequester? = null) {
    val cardWidth: Dp = if (row.large) pt(560) else pt(400)
    val cardHeight: Dp = if (row.large) pt(315) else pt(225)
    @Composable
    fun card(index: Int, id: String) = (if (index == 0 && entry != null) Modifier.focusRequester(entry) else Modifier).tvFocusMemory(model.focus, "${row.type}.$id")
    Column(Modifier.fillMaxWidth()) {
        RowTitle(row.title)
        LazyRow(Modifier.focusRestorer(), horizontalArrangement = Arrangement.spacedBy(pt(30)), contentPadding = PaddingValues(horizontal = pt(50), vertical = pt(20))) {
            itemsIndexed(row.scenes, key = { _, s -> "${row.type}.${s.id}" }) { index, scene ->
                TvSceneTile(scene, { TvNav.push(TvSceneDetailRoute(scene.id, scene)) }, card(index, scene.id), cardWidth + pt(10), cardHeight + pt(5))
            }
            itemsIndexed(row.performers, key = { _, p -> "${row.type}.${p.id}" }) { index, p ->
                TvPerformerCard(p, { TvNav.push(TvPerformerDetailRoute(p.id, p.name)) }, card(index, p.id))
            }
            itemsIndexed(row.studios, key = { _, s -> "${row.type}.${s.id}" }) { index, s ->
                TvStudioCard(s, { TvNav.push(TvStudioDetailRoute(s.id, s.name)) }, card(index, s.id))
            }
            itemsIndexed(row.galleries, key = { _, g -> "${row.type}.${g.id}" }) { index, g ->
                TvGalleryCard(g, { TvNav.push(TvGalleryDetailRoute(g.id, g.displayTitle, g)) }, card(index, g.id))
            }
            row.seeAllSort?.let { sort ->
                item(key = "${row.type}.seeAll") {
                    TvSeeAllCard({ TvNav.push(TvScenesRoute(sort)) }, cardWidth, cardHeight, Modifier.tvFocusMemory(model.focus, "${row.type}.seeAll"))
                }
            }
        }
    }
}
