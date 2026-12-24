package de.letzgo.stashy.ui.detail

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.bottomBarContentPadding
import de.letzgo.stashy.ui.uniqueItemsIndexed
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.itemsIndexed
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.PullToRefreshDefaults
import androidx.compose.material3.pulltorefresh.pullToRefresh
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.unit.dp
import de.letzgo.stashy.data.CatalogCardBadge
import de.letzgo.stashy.data.CatalogCardColumnScope
import de.letzgo.stashy.data.PerformerBadgeType
import de.letzgo.stashy.data.CatalogPrefs
import de.letzgo.stashy.data.DetailRepository
import de.letzgo.stashy.data.FilterMode
import de.letzgo.stashy.data.SortCatalog
import de.letzgo.stashy.data.Gallery
import de.letzgo.stashy.data.Performer
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.data.StashGroup
import de.letzgo.stashy.data.StashImage
import de.letzgo.stashy.data.Studio
import de.letzgo.stashy.data.StudioCountsStore
import de.letzgo.stashy.data.SubStudios
import de.letzgo.stashy.data.SubTags
import de.letzgo.stashy.data.TagHierarchyStore
import de.letzgo.stashy.data.TagSubtreeCountsStore
import de.letzgo.stashy.data.Tag
import de.letzgo.stashy.data.CatalogRepository
import de.letzgo.stashy.data.SortOption
import de.letzgo.stashy.ui.Nav
import de.letzgo.stashy.ui.PagedList
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.components.SceneCard
import de.letzgo.stashy.ui.noRippleClickable
import de.letzgo.stashy.ui.scene.SceneDetailScreen
import de.letzgo.stashy.ui.catalog.CatalogChromeSlot
import de.letzgo.stashy.ui.catalog.CatalogController
import de.letzgo.stashy.ui.catalog.LoadErrorFooter
import de.letzgo.stashy.ui.catalog.ImageFeedGridModel
import de.letzgo.stashy.ui.catalog.ImageMediaKindHolder
import de.letzgo.stashy.ui.filter.CardColumnsCard
import de.letzgo.stashy.ui.filter.CatalogFilterSortSheet
import de.letzgo.stashy.ui.filter.ImageListMediaKind
import de.letzgo.stashy.ui.filter.ImageMediaTypeCard
import de.letzgo.stashy.ui.filter.ImagesFeedAutoplaySettingsCard
import de.letzgo.stashy.ui.catalog.imageFeedItems
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.serialization.json.JsonObject

/** Scope that outlives recomposition: the Screen object keeps its lists while it is on the stack. */
internal fun screenScope() = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

/**
 * The linked lists of one detail screen (iOS: `DetailLinked*FilterModel`s + the
 * `StashDBViewModel` detail arrays). A null scope means the section does not exist there.
 *
 * Every section is a [CatalogController] of its [FilterMode] — the same filter & sort sheet as
 * the Home catalog of that type (saved filters, sort, presets, criteria editor) — with the
 * entity scope layered last (`CatalogQuery.scope`), so nothing in the sheet can widen the list
 * beyond this entity. Sorts are session only; the Settings default filter never applies here
 * (`scope != null`).
 */
internal class LinkedCatalog(
    private val scope: CoroutineScope,
    val order: List<DetailTab>,
    sceneScope: JsonObject? = null,
    galleryScope: JsonObject? = null,
    studioScope: JsonObject? = null,
    performerScope: JsonObject? = null,
    tagScope: JsonObject? = null,
    groupScope: JsonObject? = null,
    imageScope: JsonObject? = null,
    val sceneContext: DetailViewContext? = null,
    /** Performer page: studios and tags it lists open filtered on this performer (iOS `filterPerformerId`). */
    val opensFilteredOnPerformerId: String? = null,
    /** Scene / gallery counts known from the list item, so the first tab is right before loading. */
    var previewScenes: Int = 0,
    var previewGalleries: Int = 0,
    var previewImages: Int = 0,
    /** 1/row draws the grouped feed (false: always the thumbnail grid, iOS Studio detail). */
    val usesImageFeed: Boolean = true,
    /** Count of sections the owning screen draws itself ([DetailTab.AppearsWith]); 0 hides them. */
    private val screenCount: (DetailTab) -> Int = { 0 },
    /** Sorts only this screen's scenes offer (a group's scene number). */
    private val sceneExtraSorts: List<SortOption> = emptyList(),
    /**
     * Studio page: every section but the sub-studios scopes on this studio, with the depth of
     * "Include sub-studio content" read at query time (a switch change refetches the sections).
     */
    val studioContentId: String? = null,
    /**
     * Tag page: every section but the sub-tags scopes on this tag, with the depth of
     * "Include sub-tag content" read at query time (a switch change refetches the sections).
     */
    val tagContentId: String? = null,
    /** Sort the tag section starts with (a tag page lists its sub-tags by name). */
    private val tagSortRaw: String = "sceneCountDesc",
) {
    /** Per row of the Images section (iOS `CatalogCardColumnScope.images`, set in the images sheet). */
    val imageColumns: Int get() = CatalogPrefs.cardColumns(CatalogCardColumnScope.Images).raw

    private fun <T> controller(
        mode: FilterMode,
        entityScope: JsonObject?,
        sortRaw: String,
        perPage: Int,
        persistSort: (SortOption) -> Unit = {},
        extraLive: () -> JsonObject = { JsonObject(emptyMap()) },
        extraSorts: List<SortOption> = emptyList(),
    ): CatalogController<T>? = entityScope?.let { s ->
        CatalogController(
            mode, scope,
            tabId = null,
            scope = s,
            dynamicScope = studioContentId?.takeIf { mode != FilterMode.Studios }?.let { id ->
                { SubStudios.studioScope(mode, id, StudioCountsStore.includeSubStudios) }
            } ?: tagContentId?.takeIf { mode != FilterMode.Tags }?.let { id ->
                { SubTags.tagScope(id, TagHierarchyStore.includeSubTagContent) }
            },
            initialSort = extraSorts.firstOrNull { it.raw == sortRaw }
                ?: SortCatalog.option(mode, sortRaw) ?: SortCatalog.option(mode, SortCatalog.defaultRaw(mode)),
            extraSorts = extraSorts,
            extraLive = extraLive,
            persistSort = persistSort,
            perPage = perPage,
            fetch = { q, page, per -> DetailRepository.findScoped(q, page, per) },
        )
    }

    /** Scenes (iOS detail scene sort: `DetailViewsSortConfig_<context>`, session override on change). */
    val sceneController = controller<Scene>(
        FilterMode.Scenes, sceneScope,
        // A list-specific sort (a group's "Scene Number") is not a `DetailSort.Scene`: keep it.
        sortRaw = sceneContext?.let { ctx ->
            DetailViewConfig.sortOption(ctx).takeIf { raw -> sceneExtraSorts.any { it.raw == raw } }
                ?: DetailViewConfig.sceneSort(ctx).raw
        } ?: DetailSort.Scene.DateDesc.raw,
        perPage = 20,
        persistSort = { s -> sceneContext?.let { DetailViewConfig.setSortOption(it, s.raw) } },
        extraSorts = sceneExtraSorts,
    )
    val galleryController = controller<Gallery>(FilterMode.Galleries, galleryScope, "dateDesc", 20)
    val studioController = controller<Studio>(FilterMode.Studios, studioScope, "nameAsc", 20)
    val performerController = controller<Performer>(FilterMode.Performers, performerScope, "nameAsc", 20)
    val tagController = controller<Tag>(FilterMode.Tags, tagScope, tagSortRaw, 40)
    val groupController = controller<StashGroup>(FilterMode.Groups, groupScope, "nameAsc", 20)

    /** iOS `liveFilterMediaKind` of the Images section ("Type": Any / Image / Video). */
    val imageKind = ImageMediaKindHolder()
    /**
     * Images section (iOS `DetailLinkedImagesFilterModel`): filter, sort (`dateDesc`, session
     * only), Type and criteria from the images sheet.
     */
    val imageController = controller<StashImage>(
        FilterMode.Images, imageScope, DetailSort.Image.DateDesc.raw, CatalogRepository.pageSize(FilterMode.Images),
        extraLive = { imageKind.kind.pathCriterion?.let { JsonObject(mapOf("path" to it)) } ?: JsonObject(emptyMap()) },
    )

    /**
     * iOS `PerformerScopedDetail`: a tag or studio opened from a performer's page starts with the
     * performer as a removable criterion in its scenes, galleries and images.
     */
    fun startFilteredOnPerformer(performerId: String?) {
        performerId ?: return
        val crit = kotlinx.serialization.json.buildJsonObject {
            put("performers", kotlinx.serialization.json.buildJsonObject {
                put("value", kotlinx.serialization.json.JsonArray(listOf(kotlinx.serialization.json.JsonPrimitive(performerId))))
                put("modifier", kotlinx.serialization.json.JsonPrimitive("INCLUDES"))
            })
        }
        listOfNotNull(sceneController, galleryController, imageController).forEach { it.criteria.load(crit) }
    }

    val scenes: PagedList<Scene>? get() = sceneController?.list
    val galleries: PagedList<Gallery>? get() = galleryController?.list
    val studios: PagedList<Studio>? get() = studioController?.list
    val performers: PagedList<Performer>? get() = performerController?.list
    val tags: PagedList<Tag>? get() = tagController?.list
    val groups: PagedList<StashGroup>? get() = groupController?.list
    val images: PagedList<StashImage>? get() = imageController?.list
    /** Grouped 1/row feed of the Images section (iOS `LinkedImagesCatalogGrid` / `ImagesView(gallery:)`). */
    val imageFeed = ImageFeedGridModel()

    /** Every section except Images (whose sheet adds its own cards). */
    val plainControllers: List<CatalogController<*>> get() =
        listOfNotNull(sceneController, galleryController, studioController, performerController, tagController, groupController)

    private val controllers: List<CatalogController<*>> get() = plainControllers + listOfNotNull(imageController)

    private var started = false

    fun loadAll(force: Boolean = false) {
        if (started && !force) return
        started = true
        // First appearance also loads the saved filters the sheets offer.
        controllers.forEach { c -> if (c.list.loadedOnce) c.refresh() else c.onAppear() }
    }

    fun controller(tab: DetailTab): CatalogController<*>? = when (tab) {
        DetailTab.Scenes -> sceneController
        DetailTab.Galleries -> galleryController
        DetailTab.Studios -> studioController
        DetailTab.Performers -> performerController
        DetailTab.Tags -> tagController
        DetailTab.Groups -> groupController
        DetailTab.Images -> imageController
        DetailTab.AppearsWith -> null
    }

    fun list(tab: DetailTab): PagedList<*>? = controller(tab)?.list

    /** The sheet narrows [tab] (filter, preset, criteria — and Type for Images). */
    fun isFiltered(tab: DetailTab): Boolean {
        val c = controller(tab) ?: return false
        return c.isFilterActive || (tab == DetailTab.Images && imageKind.kind != ImageListMediaKind.All)
    }

    /** iOS `effectiveScenes` — once the first fetch is done the server count wins. */
    val effectiveScenes: Int get() = scenes?.let { if (it.loadedOnce) it.totalCount else maxOf(it.totalCount, previewScenes) } ?: 0
    val effectiveGalleries: Int get() = maxOf(galleries?.totalCount ?: 0, previewGalleries)
    val effectiveImages: Int get() = maxOf(images?.totalCount ?: 0, previewImages)

    fun count(tab: DetailTab): Int = visibleCount(
        when (tab) {
            DetailTab.Scenes -> effectiveScenes
            DetailTab.Galleries -> effectiveGalleries
            DetailTab.Images -> effectiveImages
            DetailTab.AppearsWith -> screenCount(tab)
            else -> list(tab)?.totalCount ?: 0
        },
        // A section that failed to load keeps its tab, with the error and a retry in it.
        isFiltered(tab) || list(tab)?.let { it.error != null && it.items.isEmpty() } == true,
    )

    /**
     * Studio / tag page: what the studio or tag and its sub-studios / sub-tags hold of [tab]
     * (`scene_count(depth: -1)` & co. from [StudioCountsStore] / [TagSubtreeCountsStore]);
     * null elsewhere, for other sections and until known.
     */
    fun subContentCount(tab: DetailTab): Int? {
        studioContentId?.let { id ->
            val known = StudioCountsStore.known(id) ?: return null
            return when (tab) {
                DetailTab.Scenes -> known.sceneCountAll
                DetailTab.Galleries -> known.galleryCountAll
                else -> null
            }
        }
        tagContentId?.let { id ->
            val known = TagSubtreeCountsStore.known(id) ?: return null
            return when (tab) {
                DetailTab.Scenes -> known.sceneCountAll
                DetailTab.Galleries -> known.galleryCountAll
                DetailTab.Images -> known.imageCountAll
                DetailTab.Performers -> known.performerCountAll
                else -> null
            }
        }
        return null
    }

    /**
     * iOS `availableTabs`. A studio / tag keeps the sections its sub-studios / sub-tags fill
     * ([SubStudios.keepsSection]), so "Include sub-… content" stays reachable on a parent.
     */
    val available: List<DetailTab> get() = order.filter { SubStudios.keepsSection(count(it), subContentCount(it)) }

    /**
     * iOS `SubStudioContentEmptyState` / `SubTagContentEmptyState`: the empty [tab] of a parent
     * studio or tag whose sub-studios / sub-tags hold something of it offers "Include sub-…
     * content" (the page then reloads).
     */
    fun includeSubContentAction(tab: DetailTab): Pair<String, () -> Unit>? = when {
        studioContentId != null && SubStudios.offersIncludeButton(StudioCountsStore.includeSubStudios, subContentCount(tab)) ->
            tr(R.string.include_sub_studio_content) to { StudioCountsStore.includeSubStudios = true }
        tagContentId != null && SubStudios.offersIncludeButton(TagHierarchyStore.includeSubTagContent, subContentCount(tab)) ->
            tr(R.string.include_sub_tag_content) to { TagHierarchyStore.includeSubTagContent = true }
        else -> null
    }

    val isSettled: Boolean get() = controllers.all { it.list.loadedOnce && !it.list.isLoading }

    /** Top-bar "Filter & sort" of [tab] (iOS filter & sort FAB of the `DetailLinked*` lists). */
    fun settingsSlot(tab: DetailTab): CatalogChromeSlot? {
        val c = controller(tab) ?: return null
        return CatalogChromeSlot(SF.sliderHorizontal3, isFiltered(tab), tr(R.string.action_filter_and_sort)) { c.isSheetPresented = true }
    }

    companion object {
        /**
         * A sheet filter that matches nothing keeps its tab (empty state) instead of hiding it,
         * so the auto-switch never jumps away from a list the user is filtering.
         */
        fun visibleCount(total: Int, filtered: Boolean): Int = if (filtered) maxOf(total, 1) else total
    }
}

/**
 * The filter & sort sheets of a detail screen's sections — the Home catalog sheet of each type;
 * the Images one adds Type, Per row (`CatalogCardColumnScope.images`) and feed autoplay
 * (iOS `ImagesCatalogFilterSortSheet`).
 */
@Composable
internal fun LinkedSettingsSheets(catalog: LinkedCatalog) {
    catalog.plainControllers.forEach { CatalogFilterSortSheet(it) }
    val c = catalog.imageController ?: return
    CatalogFilterSortSheet(c, onReset = { catalog.imageKind.kind = ImageListMediaKind.All }) {
        ImageMediaTypeCard(catalog.imageKind.kind) { catalog.imageKind.kind = it; c.applyLive() }
        CardColumnsCard(CatalogCardColumnScope.Images)
        ImagesFeedAutoplaySettingsCard()
    }
}

/**
 * Selected section with iOS auto-switching: when the current section turns out empty after
 * loading, jump to the first one with content.
 */
@Composable
internal fun AutoSwitchTab(catalog: LinkedCatalog, selected: DetailTab, onSelect: (DetailTab) -> Unit) {
    val available = catalog.available
    val selectedList = catalog.list(selected)
    val settledSelected = selectedList == null || (selectedList.loadedOnce && !selectedList.isLoading)
    LaunchedEffect(available, settledSelected) {
        if (selected !in available && settledSelected && available.isNotEmpty()) onSelect(available.first())
    }
}

/** Pull to refresh of the detail pages, the indicator below the top bar. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun DetailRefreshBox(onRefresh: (() -> Unit)?, isBusy: Boolean, content: @Composable () -> Unit) {
    val state = rememberPullToRefreshState()
    // Only a pull shows the indicator, not every page that loads while scrolling.
    var pulled by remember { mutableStateOf(false) }
    LaunchedEffect(pulled, isBusy) { if (pulled && !isBusy) { delay(300); pulled = false } }
    Box(Modifier.fillMaxSize().pullToRefresh(pulled, state, enabled = onRefresh != null) { pulled = true; onRefresh?.invoke() }) {
        content()
        PullToRefreshDefaults.Indicator(state, pulled, Modifier.align(Alignment.TopCenter).padding(top = detailTopPadding()))
    }
}

/**
 * Scrolling content of a detail screen: header spanning the full width, then the selected
 * section as grid (iOS `ScrollView { VStack(spacing: 12) { header; grid } .padding(16) }`).
 */
@Composable
internal fun DetailGrid(
    state: LazyGridState,
    columnsFor: (widthDp: Float) -> Int,
    header: @Composable () -> Unit,
    /** Pull to refresh (iOS `.refreshable`), null without. */
    onRefresh: (() -> Unit)? = null,
    /** The shown section loads: the pull indicator stays until it is done. */
    isBusy: Boolean = false,
    content: LazyGridScope.() -> Unit,
) = DetailRefreshBox(onRefresh, isBusy) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val columns = columnsFor(maxWidth.value - 32f)
        LazyVerticalGrid(
            columns = GridCells.Fixed(columns),
            state = state,
            contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = detailTopPadding(), bottom = bottomBarContentPadding()),
            verticalArrangement = Arrangement.spacedBy(12.dp),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier.fillMaxSize(),
        ) {
            item(key = "header", span = { GridItemSpan(maxLineSpan) }) { header() }
            content()
        }
    }
}

/** Column count per section on the current width (iOS `galleryColumns` / scene list). */
internal fun columnsFor(tab: DetailTab, widthDp: Float, imageColumns: Int): Int = when (tab) {
    DetailTab.Scenes -> adaptiveColumnCount(widthDp, 560f, 1, 4)
    // 1/row is the grouped feed: one flexible column like iOS, whatever the width.
    DetailTab.Images -> if (imageColumns == 1) 1 else adaptiveColumnCount(widthDp, 220f, 2, 8)
    else -> adaptiveColumnCount(widthDp, 220f, 2, 8)
}

/** Paged section with loading footer, empty state and infinite scroll. */
internal fun <T> LazyGridScope.pagedSection(
    list: PagedList<T>,
    key: (T) -> String,
    loadingMessage: String? = null,
    emptyIcon: ImageVector? = null,
    emptyTitle: String? = null,
    /** Button of the empty state (a studio's "Include sub-studio content"), read when it shows. */
    emptyAction: (() -> Pair<String, () -> Unit>?)? = null,
    item: @Composable (index: Int, T) -> Unit,
) {
    if (list.items.isEmpty()) {
        item(key = "state", span = { GridItemSpan(maxLineSpan) }) {
            when {
                list.isLoading || !list.loadedOnce -> LoadingFooter(loadingMessage)
                list.error != null -> LoadErrorState { list.retry() }
                emptyIcon != null && emptyTitle != null -> InlineEmptyState(emptyIcon, emptyTitle, emptyAction?.invoke())
                else -> Box(Modifier)
            }
        }
        return
    }
    uniqueItemsIndexed(list.items, key) { index, value ->
        LaunchedEffect(index, list.items.size) { list.onItemShown(index) }
        item(index, value)
    }
    if (list.isLoading) item(key = "more", span = { GridItemSpan(maxLineSpan) }) { LoadingFooter(tr(R.string.loading_more)) }
    pagingErrorItem(list)
}

/** The next page (or a reload) failed: the loaded items stay, "Retry" repeats the request. */
private fun LazyGridScope.pagingErrorItem(list: PagedList<*>) {
    if (list.error != null && !list.isLoading) item(key = "load-error", span = { GridItemSpan(maxLineSpan) }) { LoadErrorFooter { list.retry() } }
}

/** The section grid for [tab] — shared by Performer/Studio/Tag/Group details. */
internal fun LazyGridScope.linkedSection(catalog: LinkedCatalog, tab: DetailTab, gridState: LazyGridState) {
    when (tab) {
        DetailTab.Scenes -> catalog.scenes?.let { l ->
            pagedSection(l, { it.id }, null, SF.film, tr(R.string.empty_scenes_found), { catalog.includeSubContentAction(tab) }) { _, s ->
                SceneCard(s, onClick = { Nav.push(SceneDetailScreen(s.id, s)) })
            }
        }
        DetailTab.Galleries -> catalog.galleries?.let { l ->
            pagedSection(l, { it.id }, tr(R.string.loading_galleries), SF.photoOnRectangle, tr(R.string.empty_galleries_found), { catalog.includeSubContentAction(tab) }) { _, g ->
                DetailGalleryCard(g, onClick = { Nav.push(GalleryDetailScreen(g.id, g)) })
            }
        }
        DetailTab.Studios -> catalog.studios?.let { l ->
            pagedSection(l, { it.id }) { _, s -> DetailStudioCard(s, badge = CatalogCardBadge.forSort(catalog.studioController!!.sort), onClick = { Nav.push(StudioDetailScreen(s.id, s, catalog.opensFilteredOnPerformerId)) }) }
        }
        DetailTab.Performers -> catalog.performers?.let { l ->
            // A tag page's empty Performers section offers "Include sub-tag content" when its sub-tags have some.
            pagedSection(l, { it.id }, tr(R.string.loading_performers), SF.person2, tr(R.string.empty_performers_found), { catalog.includeSubContentAction(tab) }) { _, p -> DetailPerformerCard(p, badgeType = PerformerBadgeType.forSort(catalog.performerController!!.sort), onClick = { Nav.push(PerformerDetailScreen(p.id, p)) }) }
        }
        DetailTab.Tags -> catalog.tags?.let { l ->
            pagedSection(l, { it.id }) { _, t -> DetailTagCard(t, badge = CatalogCardBadge.forSort(catalog.tagController!!.sort), onClick = { Nav.push(TagDetailScreen(t.id, t, catalog.opensFilteredOnPerformerId)) }) }
        }
        DetailTab.Groups -> catalog.groups?.let { l ->
            pagedSection(l, { it.id }) { _, g -> DetailGroupCard(g, badge = CatalogCardBadge.forSort(catalog.groupController!!.sort), onClick = { Nav.push(GroupDetailScreen(g.id, g)) }) }
        }
        DetailTab.Images -> imageSection(catalog, gridState)
        // Drawn by PerformerDetailScreen (not a catalog list).
        DetailTab.AppearsWith -> Unit
    }
}

/**
 * iOS `LinkedImagesCatalogGrid` / `ImagesView(gallery:)`: 1/row is the grouped image feed
 * (sets as swipeable posts, rating + O-counter, muted autoplay; the viewer swipes in post
 * order), otherwise the multi-column thumbnail grid. Tap opens [ImageViewerScreen].
 */
internal fun LazyGridScope.imageSection(catalog: LinkedCatalog, gridState: LazyGridState, currentGalleryId: String? = null) {
    val list = catalog.images ?: return
    imageSection(
        list, useFeed = catalog.imageColumns == 1 && catalog.usesImageFeed, feedModel = catalog.imageFeed,
        sortRaw = catalog.imageController?.sort?.raw ?: "", gridState = gridState, currentGalleryId = currentGalleryId,
    )
}

/** [imageSection] over any image list (the opened gallery drives it from a catalog controller). */
internal fun LazyGridScope.imageSection(
    list: PagedList<StashImage>,
    useFeed: Boolean,
    feedModel: ImageFeedGridModel,
    sortRaw: String,
    gridState: LazyGridState,
    currentGalleryId: String? = null,
) {
    if (!useFeed) {
        pagedSection(list, { it.id }, tr(R.string.loading_images), SF.cameraFill, tr(R.string.empty_images_found)) { index, image ->
            DetailImageCard(image, prefersTitle = currentGalleryId != null, onClick = { Nav.push(ImageViewerScreen(list.items, index, onLoadMore = { list.loadMore() })) })
        }
        return
    }
    if (list.items.isEmpty()) {
        // Empty / first-load state exactly like the grid.
        pagedSection(list, { it.id }, tr(R.string.loading_images), SF.cameraFill, tr(R.string.empty_images_found)) { _, _ -> }
        return
    }
    imageFeedItems(
        model = feedModel,
        images = list.items,
        sortRaw = sortRaw,
        gridState = gridState,
        onLoadMore = { list.loadMore() },
        onImageUpdated = { updated -> list.patch { if (it.id == updated.id) updated else it } },
        currentGalleryId = currentGalleryId,
    )
    if (list.isLoading) item(key = "more", span = { GridItemSpan(maxLineSpan) }) { LoadingFooter(tr(R.string.loading_more_images)) }
    pagingErrorItem(list)
}
