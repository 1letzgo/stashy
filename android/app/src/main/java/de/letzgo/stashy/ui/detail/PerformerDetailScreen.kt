package de.letzgo.stashy.ui.detail

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.data.tools.MatchRepository
import de.letzgo.stashy.data.Downloads
import de.letzgo.stashy.ui.tools.downloads.SceneBulkDownloadDialog
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.input.KeyboardType
import de.letzgo.stashy.data.DetailRepository
import de.letzgo.stashy.data.Performer
import de.letzgo.stashy.data.PerformerEdit
import de.letzgo.stashy.data.ServerConfigManager
import de.letzgo.stashy.data.ServerTasksRepository
import de.letzgo.stashy.ui.Nav
import de.letzgo.stashy.ui.NativeConfirmDialog
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.Screen
import de.letzgo.stashy.ui.Theme
import kotlinx.coroutines.launch
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.grid.GridItemSpan
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.pulltorefresh.PullToRefreshDefaults
import androidx.compose.material3.pulltorefresh.pullToRefresh
import androidx.compose.material3.pulltorefresh.rememberPullToRefreshState
import androidx.compose.ui.Alignment
import de.letzgo.stashy.data.CoAppearanceCounts
import de.letzgo.stashy.data.CoPerformersRepository
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.material3.DropdownMenu
import androidx.compose.runtime.remember
import de.letzgo.stashy.data.CoPerformerSort
import de.letzgo.stashy.data.FilterMode
import de.letzgo.stashy.data.Page
import de.letzgo.stashy.ui.catalog.CatalogController
import de.letzgo.stashy.ui.catalog.filterSortSlot
import de.letzgo.stashy.ui.filter.CatalogFilterSortSheet
import de.letzgo.stashy.ui.components.PerformerCard
import de.letzgo.stashy.ui.components.onLongPress
import de.letzgo.stashy.ui.OverflowItem
import de.letzgo.stashy.data.Tag
import de.letzgo.stashy.data.TagCountContext
import de.letzgo.stashy.ui.NativeGroup
import de.letzgo.stashy.ui.NativeListItem
import de.letzgo.stashy.ui.NativeSectionHeader
import de.letzgo.stashy.ui.scene.EditTagsSheet
import de.letzgo.stashy.ui.scene.SceneTagsCard
import de.letzgo.stashy.ui.settings.SimpleAlert
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.ui.unit.dp

/**
 * iOS: `PerformerDetailView` — custom chrome bar (Back · sections · Favorite · Edit), header
 * card with portrait strip and the performer facts, then Scenes / Galleries / Studios / Tags /
 * Groups / Images. [preview] is the list item shown until the full performer has loaded.
 * [initialTab] (iOS `initialTab`, e.g. Images from the image feed / Feeds Clips & Pics) opens
 * that section and turns the empty-section auto-switch off, like iOS `preferredInitialTab`.
 */
class PerformerDetailScreen(val performerId: String, val preview: Performer? = null, val initialTab: DetailTab? = null) : Screen {
    override val key = "performer-$performerId"

    private val scope = screenScope()
    private var performer by mutableStateOf(preview)
    private var isFavorite by mutableStateOf(preview?.favorite ?: false)
    private var favoriteBusy by mutableStateOf(false)
    /** iOS `hotOrNotBattleLine` — "rank/total" in the Match pool, null when not listed. */
    private var battleLine by mutableStateOf<String?>(null)
    /** `details` + `urls` (not in the list fragment), loaded with the performer. */
    private var profile by mutableStateOf<de.letzgo.stashy.data.PerformerProfile?>(null)
    private var expanded by mutableStateOf(false)
    /** iOS `performerTags` — the performer's own tags, in a card under the header. */
    private var tags by mutableStateOf<List<Tag>>(emptyList())
    private var tagsExpanded by mutableStateOf(false)
    private var editingTags by mutableStateOf(false)
    private var editing by mutableStateOf(false)
    /** iOS `showingSceneDownloadOptions` (`sceneBulkDownloadDialog`). */
    private var showSceneDownloadOptions by mutableStateOf(false)
    /** The server [performerId] belongs to. */
    private val serverId = ServerConfigManager.activeConfig?.id
    /** iOS `showingAutoTagConfirmation` / `isStartingAutoTag` / `autoTagError`. */
    private var confirmingAutoTag by mutableStateOf(false)
    private var startingAutoTag by mutableStateOf(false)
    private var autoTagError by mutableStateOf<String?>(null)
    private var started = false
    private val gridState = LazyGridState()

    /** Shared-scene count per co-performer id of the last "Appears with" load (card badge). */
    private var coCounts by mutableStateOf<Map<String, CoAppearanceCounts>>(emptyMap())
    /** Next "Appears with" load drops the repository cache (pull-to-refresh). */
    private var coForceNext = false

    /**
     * "Appears with" (performers sharing scenes), loaded the first time the tab opens. Its own
     * Performers filter & sort state (the catalog sheet, scoped to this tab only): the filter goes
     * server-side into `findPerformers(ids:)`, "Shared scenes" is the default sort. The list is
     * complete after one load, so the controller's pager only ever fetches page 1.
     */
    private val coPerformers = CatalogController<Performer>(
        FilterMode.Performers, scope,
        tabId = null,
        initialSort = CoPerformerSort.Default,
        persistSort = {},
        fetch = { q, page, _ ->
            if (page > 1) Page(0, emptyList())
            else {
                val force = coForceNext
                coForceNext = false
                val list = CoPerformersRepository.load(performerId, q, force)
                coCounts = list.associate { it.performer.id to it.shared }
                Page(list.size, list.map { it.performer })
            }
        },
    )

    private val catalog = LinkedCatalog(
        scope,
        order = listOf(DetailTab.Scenes, DetailTab.Galleries, DetailTab.Images, DetailTab.Studios, DetailTab.Tags, DetailTab.Groups, DetailTab.AppearsWith),
        sceneScope = DetailRepository.scope("performers", performerId),
        galleryScope = DetailRepository.scope("performers", performerId),
        studioScope = DetailRepository.scope("performers", performerId),
        tagScope = DetailRepository.scope("performers", performerId),
        groupScope = DetailRepository.scope("performers", performerId),
        imageScope = DetailRepository.scope("performers", performerId),
        opensFilteredOnPerformerId = performerId,
        sceneContext = DetailViewContext.Performer,
        previewScenes = preview?.sceneCount ?: 0,
        previewGalleries = preview?.galleryCount ?: 0,
        // "Appears with" only for a performer with at least one scene, gallery or image.
        screenCount = { tab ->
            val p = performer
            val any = p != null && ((p.sceneCount ?: 0) > 0 || (p.galleryCount ?: 0) > 0 || (p.imageCount ?: 0) > 0)
            if (tab == DetailTab.AppearsWith && any) 1 else 0
        },
    )

    // iOS init: no scene signal → open Galleries instead of an empty Scenes stack.
    private var tab by mutableStateOf(initialTab ?: if ((preview?.sceneCount ?: 1) > 0) DetailTab.Scenes else DetailTab.Galleries)

    init {
        // iOS `PerformerDetailView.onReceive(PerformerImageUpdated)` — the header shows the new picture.
        scope.launch {
            de.letzgo.stashy.data.PerformerEvents.events.collect { event ->
                performer?.let { p -> event.applyTo(p).takeIf { it != p }?.let { performer = it } }
            }
        }
    }

    private fun load() {
        catalog.loadAll(force = true)
        scope.launch {
            runCatching { DetailRepository.performer(performerId) }.getOrNull()?.let {
                performer = it
                isFavorite = it.favorite ?: false
            }
        }
        scope.launch { DetailRepository.performerProfile(performerId)?.let { profile = it } }
        scope.launch { runCatching { DetailRepository.performerTags(performerId) }.getOrNull()?.let { tags = it } }
    }

    private fun loadCoPerformers(force: Boolean) {
        val list = coPerformers.list
        if (force) {
            coForceNext = true
            coPerformers.refresh()
        } else if (!list.loadedOnce && !list.isLoading) {
            coPerformers.onAppear()
        }
    }

    /**
     * "Appears with" tab: the co-performers as the Performers catalog grid ([PerformerCard], shared
     * scene count as badge whatever the sort), in the order of the tab's sort (default: most shared
     * most shared first). Tap → what both share ([SharedAppearancesScreen]); long-press → "Open performer".
     */
    private fun LazyGridScope.appearsWithSection() {
        val list = coPerformers.list
        when {
            list.items.isEmpty() -> item(key = "appears-with-state", span = { GridItemSpan(maxLineSpan) }) {
                when {
                    list.isLoading || !list.loadedOnce -> LoadingFooter(tr(R.string.loading_performers))
                    list.error != null -> LoadErrorState(tr(R.string.error_load_performers_2)) { loadCoPerformers(force = true) }
                    coPerformers.isFilterActive -> InlineEmptyState(SF.person2, tr(R.string.empty_performers_match_filter))
                    else -> InlineEmptyState(SF.person2, tr(R.string.empty_shared_scenes_galleries_or_images))
                }
            }
            // Repository list is distinctBy id, so the keys are unique.
            else -> items(list.items, key = { "co-${it.id}" }) { p -> CoPerformerCard(p, coCounts[p.id] ?: CoAppearanceCounts()) }
        }
    }

    @Composable
    private fun CoPerformerCard(other: Performer, shared: CoAppearanceCounts) {
        var menu by remember { mutableStateOf(false) }
        Box {
            PerformerCard(
                other, Modifier.onLongPress { menu = true },
                badge = SF.person2 to "${shared.total}",
                onClick = { Nav.push(SharedAppearancesScreen(performerId, performer?.name ?: "", other.id, other.name, performer, other, shared)) },
            )
            DropdownMenu(menu, onDismissRequest = { menu = false }, containerColor = Theme.palette.secondaryBackground) {
                OverflowItem(tr(R.string.action_open_performer), SF.personFill, { menu = false }) { Nav.push(PerformerDetailScreen(other.id, other)) }
            }
        }
    }

    private fun toggleFavorite() {
        if (favoriteBusy) return
        favoriteBusy = true
        val new = !isFavorite
        isFavorite = new
        scope.launch {
            if (!DetailRepository.setPerformerFavorite(performerId, new)) {
                isFavorite = !new
                detailToast(tr(R.string.error_update_favorite))
            }
            favoriteBusy = false
        }
    }

    /** Runs the server's Auto Tag for this performer only (iOS `startAutoTag`). */
    private fun startAutoTag() {
        if (startingAutoTag) return
        startingAutoTag = true
        scope.launch {
            val result = ServerTasksRepository.autoTagPerformer(performerId, serverId)
            startingAutoTag = false
            if (result.ok) detailToast(tr(R.string.hint_added_to_servers_job_queue))
            else autoTagError = result.error ?: tr(R.string.hint_server_did_not_start_task)
        }
    }

    @Composable
    override fun Content() {
        LaunchedEffect(Unit) { if (!started) { started = true; load() } }
        // iOS: `.task(id: displayPerformer.id)` → `HotOrNotBattleDisplay.fetchRankSlashTotal`.
        LaunchedEffect(performerId) { battleLine = MatchRepository.fetchRankSlashTotal(performerId) }
        if (initialTab == null) AutoSwitchTab(catalog, tab) { tab = it }
        LaunchedEffect(tab) { if (tab == DetailTab.AppearsWith) loadCoPerformers(force = false) }
        val p = performer
        val appearsWith = tab == DetailTab.AppearsWith

        Box(Modifier.fillMaxSize().background(Theme.palette.background)) {
            DetailGrid(
                gridState, { w -> columnsFor(tab, w, catalog.imageColumns) }, header = { Header(p) },
                onRefresh = { if (appearsWith) loadCoPerformers(force = true) else load() },
                isBusy = if (appearsWith) coPerformers.list.isLoading else catalog.list(tab)?.isLoading == true,
            ) {
                if (appearsWith) appearsWithSection() else linkedSection(catalog, tab, gridState)
            }
            // iOS: the scenes tab adds `SceneBulkDownloadChrome.slot` (contextual, before filter & sort).
            val extra = when (tab) {
                DetailTab.Scenes -> listOfNotNull(sceneBulkDownloadSlot { showSceneDownloadOptions = true })
                else -> emptyList()
            } + listOfNotNull(
                if (de.letzgo.stashy.data.ServerAccess.canEdit) ChromeSlot(SF.tag, tr(R.string.auto_tag)) { if (!startingAutoTag && p != null) confirmingAutoTag = true } else null,
            )
            DetailTopBar(
                p?.name ?: "", catalog.available, tab, { tab = it }, extra,
                settings = if (appearsWith) filterSortSlot(coPerformers) else catalog.settingsSlot(tab),
                // "Appears with" sorts by shared scenes, offered in its sheet only.
                sort = if (appearsWith) null else catalog.controller(tab),
                isFavorite = isFavorite, favoriteBusy = favoriteBusy, onFavorite = ::toggleFavorite,
                onEdit = { editing = true }, editLabel = tr(R.string.action_edit_performer),
            )
        }

        if (confirmingAutoTag) NativeConfirmDialog(
            tr(R.string.confirm_auto_tag_performer_arg, p?.name ?: ""), tr(R.string.hint_auto_tag_performer_confirm),
            onDismiss = { confirmingAutoTag = false }, confirmLabel = tr(R.string.auto_tag),
            onConfirm = { confirmingAutoTag = false; startAutoTag() },
        )
        autoTagError?.let { SimpleAlert(tr(R.string.auto_tag), it) { autoTagError = null } }

        LinkedSettingsSheets(catalog)
        CatalogFilterSortSheet(coPerformers, extraSorts = CoPerformerSort.options)
        if (editing && p != null) EditPerformerSheet(p, tags, onDismiss = { editing = false }, onSaved = { performer = it })
        if (editingTags) {
            EditTagsSheet(
                tags.map { it.id }.toSet(),
                save = { ids -> check(DetailRepository.setPerformerTags(performerId, ids)) },
                onDismiss = { editingTags = false },
                countContext = TagCountContext.Performers,
                onSaved = { tags = sortedTags(it) },
            )
        }
        if (showSceneDownloadOptions) {
            SceneBulkDownloadDialog(Downloads.SceneDownloadScope.Performer(performerId), performer?.name ?: "", performer?.sceneCount) { showSceneDownloadOptions = false }
        }
    }

    private fun sortedTags(list: List<Tag>) = list.sortedWith(compareBy(String.CASE_INSENSITIVE_ORDER) { it.name })

    /**
     * Header as a [DetailHeroCard] (like tag / studio / gallery): the portrait blurred as the band
     * backdrop with the facts on it, sharp in the circle on the band edge (top-biased crop so the
     * face shows; tap → fullscreen); name + disambiguation + Feeds pill below, then the
     * the details text. The image URL follows [Performer.imagePath], so an image changed via
     * [de.letzgo.stashy.data.PerformerEvents] updates band and circle. Below it, when the
     * performer has tags, the scene page's Tags card.
     */
    @Composable
    private fun Header(p: Performer?) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            HeroCard(p)
            if (tags.isNotEmpty()) SceneTagsCard(tags, tagsExpanded, { tagsExpanded = !tagsExpanded }, { editingTags = true })
        }
    }

    @Composable
    private fun HeroCard(p: Performer?) {
        val name = p?.name ?: ""
        val items = p?.let { DetailFormatting.performer(it, catalog.galleries?.totalCount ?: 0, battleLine) } ?: emptyList()
        val url = p?.let { performerThumbnailURL(it.id, it.imagePath) }
        val disambiguation = p?.disambiguation?.takeIf { it.isNotBlank() }
        val details = profile?.details?.takeIf { it.isNotBlank() }
        // All links (`urls`, older servers `url`), listed only when expanded like on iOS.
        val links = profile?.urls.orEmpty().map { it.trim() }.filter { it.isNotEmpty() }.distinct()
        var fullscreen by remember { mutableStateOf<HeroImageFullscreenItem?>(null) }
        fullscreen?.let { HeroImageFullscreen(it) { fullscreen = null } }
        DetailHeroCard(
            title = name,
            // iOS shows no disambiguation / details / links in the header; they appear only expanded.
            subtitle = disambiguation.takeIf { expanded },
            items = items,
            description = details.takeIf { expanded },
            expanded = expanded,
            onToggle = { expanded = !expanded },
            hero = url?.let {
                DetailHero(
                    DetailHero.Style.Cover, it, Color.Black, tr(R.string.action_open_image), { fullscreen = HeroImageFullscreenItem(it, name) },
                    backdropAlignment = HeroPortraitBias,
                ) { HeroPicture(it, name, ContentScale.Crop, SF.personFill, alignment = HeroPortraitBias) }
            } ?: DetailHero(DetailHero.Style.Cover, null, Color.Black, tr(R.string.action_open_image), null) { HeroPlaceholder(SF.personFill) },
            // iOS: two full rows of the 4-column grid.
            collapsedItemCount = 8,
            titleAccessory = p?.let { perf -> { color -> FeedsPill(color) { DetailFeedsLink.navigate(DetailFeedsLink.Target.Performer(perf.id, perf.name)) } } },
            footer = links.takeIf { expanded && it.isNotEmpty() }?.let { l -> { HeaderLinks(l) } },
            footerHasMore = disambiguation != null || details != null || links.isNotEmpty(),
        )
    }

    /** iOS: `EditPerformerSheet`. */
    @Composable
    private fun EditPerformerSheet(performer: Performer, currentTags: List<Tag>, onDismiss: () -> Unit, onSaved: (Performer) -> Unit) {
        // The picker only chooses; Save below writes them with the rest (unchanged = not sent).
        var editedTags by remember(performer.id) { mutableStateOf(currentTags) }
        var pickingTags by remember { mutableStateOf(false) }
        val fields = androidx.compose.runtime.remember(performer.id) {
            listOf(
                EditSection(tr(R.string.identity), listOf(
                    EditField(tr(R.string.name), performer.name),
                    EditField(tr(R.string.disambiguation), performer.disambiguation ?: ""),
                    EditField(tr(R.string.aliases_comma_separated), performer.aliasList.orEmpty().joinToString(", ")),
                    EditField(tr(R.string.gender), performer.gender ?: ""),
                    EditField(tr(R.string.birthdate_yyyy_mm_dd), performer.birthdate ?: "", isDate = true),
                    EditField(tr(R.string.country), performer.country ?: ""),
                    EditField(tr(R.string.ethnicity), performer.ethnicity ?: ""),
                )),
                EditSection(tr(R.string.body), listOf(
                    EditField(tr(R.string.height_cm), performer.heightCm?.toString() ?: "", KeyboardType.Number),
                    EditField(tr(R.string.weight_kg), performer.weight?.toString() ?: "", KeyboardType.Number),
                    EditField(tr(R.string.measurements), performer.measurements ?: ""),
                    EditField(tr(R.string.fake_tits), performer.fakeTits ?: ""),
                    EditField(tr(R.string.penis_length_cm), performer.penisLength?.toString() ?: "", KeyboardType.Decimal),
                )),
                EditSection(tr(R.string.other), listOf(
                    EditField(tr(R.string.career_length), performer.careerLength ?: ""),
                    EditField(tr(R.string.tattoos), performer.tattoos ?: ""),
                    EditField(tr(R.string.piercings), performer.piercings ?: ""),
                    EditField(tr(R.string.rating_0_100), performer.rating100?.toString() ?: "", KeyboardType.Number),
                )),
            )
        }
        val f = fields.flatMap { it.fields }.associateBy { it.label }
        EditEntitySheet(
            title = tr(R.string.action_edit_performer), sections = fields,
            deleteLabel = tr(R.string.action_delete_performer), deleteTitle = tr(R.string.action_delete_performer), entityName = performer.name,
            onDismiss = onDismiss,
            onSave = {
                val edit = PerformerEdit(
                    name = f.getValue(tr(R.string.name)).trimmed,
                    disambiguation = f.getValue(tr(R.string.disambiguation)).optional,
                    birthdate = f.getValue(tr(R.string.birthdate_yyyy_mm_dd)).optional,
                    country = f.getValue(tr(R.string.country)).optional,
                    gender = f.getValue(tr(R.string.gender)).optional,
                    ethnicity = f.getValue(tr(R.string.ethnicity)).optional,
                    heightCm = EditParsing.int(f.getValue(tr(R.string.height_cm)).value),
                    weight = EditParsing.int(f.getValue(tr(R.string.weight_kg)).value),
                    measurements = f.getValue(tr(R.string.measurements)).optional,
                    fakeTits = f.getValue(tr(R.string.fake_tits)).optional,
                    penisLength = EditParsing.decimal(f.getValue(tr(R.string.penis_length_cm)).value),
                    careerLength = f.getValue(tr(R.string.career_length)).optional,
                    tattoos = f.getValue(tr(R.string.tattoos)).optional,
                    piercings = f.getValue(tr(R.string.piercings)).optional,
                    aliasList = EditParsing.aliases(f.getValue(tr(R.string.aliases_comma_separated)).value),
                    rating100 = EditParsing.rating(f.getValue(tr(R.string.rating_0_100)).value),
                    tagIds = editedTags.map { it.id }.takeIf { it.toSet() != currentTags.map { t -> t.id }.toSet() },
                )
                val ok = DetailRepository.updatePerformer(performer.id, edit)
                if (ok) {
                    onSaved(performer.copy(
                        name = edit.name, disambiguation = edit.disambiguation, birthdate = edit.birthdate, country = edit.country,
                        gender = edit.gender, ethnicity = edit.ethnicity, heightCm = edit.heightCm, weight = edit.weight,
                        measurements = edit.measurements, fakeTits = edit.fakeTits, penisLength = edit.penisLength,
                        careerLength = edit.careerLength, tattoos = edit.tattoos, piercings = edit.piercings,
                        aliasList = edit.aliasList, rating100 = edit.rating100,
                    ))
                    if (edit.tagIds != null) tags = sortedTags(editedTags)
                    detailToast(tr(R.string.performer_updated))
                } else detailToast(tr(R.string.error_update_performer))
                ok
            },
            onDelete = {
                DetailRepository.deletePerformer(performer.id)
                detailToast(tr(R.string.performer_deleted))
                Nav.pop()
            },
            extraSections = {
                Spacer(Modifier.height(20.dp))
                NativeSectionHeader(tr(R.string.tags))
                NativeGroup {
                    NativeListItem(
                        editedTags.joinToString(", ") { it.name }.ifEmpty { tr(R.string.none) },
                        icon = SF.tag, onClick = { pickingTags = true },
                    )
                }
            },
        )
        if (pickingTags) {
            EditTagsSheet(
                editedTags.map { it.id }.toSet(),
                save = {},
                onDismiss = { pickingTags = false },
                countContext = TagCountContext.Performers,
                onSaved = { editedTags = sortedTags(it) },
            )
        }
    }
}
