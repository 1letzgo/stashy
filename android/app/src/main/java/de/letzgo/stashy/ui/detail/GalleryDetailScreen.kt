package de.letzgo.stashy.ui.detail

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.tools.downloads.GalleryDownloadOptionsDialog
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.lazy.grid.LazyGridState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import de.letzgo.stashy.data.CatalogCardColumnScope
import de.letzgo.stashy.data.CatalogCardColumns
import de.letzgo.stashy.data.CatalogPrefs
import de.letzgo.stashy.data.DetailRepository
import de.letzgo.stashy.data.FilterMode
import de.letzgo.stashy.data.Gallery
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.data.SortCatalog
import de.letzgo.stashy.data.StashImage
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.Nav
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.catalog.CatalogChromeSlot
import de.letzgo.stashy.ui.catalog.CatalogController
import de.letzgo.stashy.ui.catalog.ImageDeleteConfirmation
import de.letzgo.stashy.ui.catalog.ImageFeedGridModel
import de.letzgo.stashy.ui.catalog.ImageSelectionController
import de.letzgo.stashy.ui.catalog.SelectableImageCell
import de.letzgo.stashy.ui.PagedList
import androidx.compose.foundation.lazy.grid.LazyGridScope
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.SelectAll
import de.letzgo.stashy.ui.catalog.ImageMediaKindHolder
import de.letzgo.stashy.ui.filter.CardColumnsCard
import de.letzgo.stashy.ui.filter.CatalogFilterSortSheet
import de.letzgo.stashy.ui.filter.ImageListMediaKind
import de.letzgo.stashy.ui.filter.ImageMediaTypeCard
import de.letzgo.stashy.ui.filter.ImagesFeedAutoplaySettingsCard
import de.letzgo.stashy.ui.Screen
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.scene.EditPerformersSheet
import de.letzgo.stashy.ui.scene.EditStudioSheet
import de.letzgo.stashy.ui.scene.EditTagsSheet
import de.letzgo.stashy.ui.scene.EditGalleryScenesSheet
import de.letzgo.stashy.data.IdName
import de.letzgo.stashy.data.TagCountContext
import de.letzgo.stashy.ui.NativeGroup
import de.letzgo.stashy.ui.NativeListItem
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import de.letzgo.stashy.ui.NativeSectionHeader
import de.letzgo.stashy.ui.scene.ScenePerformersStudioCard
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.size
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.ui.Alignment
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import coil3.compose.SubcomposeAsyncImage
import de.letzgo.stashy.ui.StashyColors
import kotlinx.coroutines.launch
import kotlinx.serialization.json.JsonObject

/**
 * iOS: `ImagesView(gallery:)` for an opened gallery — top bar Back · Edit · Select · Download, one header card
 * with the cover as a hero and the gallery title + IMAGES / DATE / ORGANIZED overlaid on it
 * (plain card without a picture; description below, expandable), the scene-detail Metadata card (only when set), then the image grid (2/row) or the grouped feed (1/row). The top bar's "Settings"
 * opens the images filter & sort sheet (iOS `ImagesCatalogFilterSortSheet` with
 * `DetailLinkedImagesFilterModel(scope: .gallery(id))`): filter, sort, Type, Per row
 * (`openedGallery` scope), autoplay toggles and the criteria editor. The `galleries` INCLUDES
 * scope is layered last, so no saved filter or criterion can widen the list beyond this gallery.
 * Tapping an image opens [ImageViewerScreen].
 */
class GalleryDetailScreen(
    val galleryId: String,
    val preview: Gallery? = null,
    /** iOS `forceOneColumnFeed` (opened from an image-feed avatar): 1/row until the sheet's "Per row" is used. */
    val forceOneColumnFeed: Boolean = false,
) : Screen {
    override val key = "gallery-$galleryId"

    private val scope = screenScope()
    private var gallery by mutableStateOf(preview)
    private var expanded by mutableStateOf(false)
    private var editing by mutableStateOf(false)
    /** Performers / Studio card pencils (`galleryUpdate` performer_ids / studio_id). */
    private var editingPerformers by mutableStateOf(false)
    private var editingStudio by mutableStateOf(false)
    /** Scenes linked to the gallery, shown in its Metadata card. */
    private var linkedScenes by mutableStateOf<List<Scene>>(emptyList())
    /** iOS `showingGalleryDownloadOptions` (`GalleryDownloadOptionsAlert`). */
    private var showDownloadOptions by mutableStateOf(false)
    private var started = false
    /** iOS `ignoreForcedOneColumnFeed`. */
    private var ignoreForcedColumns by mutableStateOf(false)
    private val forcedColumns: CatalogCardColumns? get() = if (forceOneColumnFeed && !ignoreForcedColumns) CatalogCardColumns.One else null
    private val gridState = LazyGridState()

    /** iOS `liveFilterMediaKind` ("Type": Any / Image / Video). */
    private val kind = ImageMediaKindHolder()
    private val images = CatalogController<StashImage>(
        FilterMode.Images, scope,
        tabId = null,
        scope = DetailRepository.scope("galleries", galleryId),
        initialSort = SortCatalog.option(FilterMode.Images, DetailViewConfig.imageSort(DetailViewContext.Gallery).raw),
        extraLive = { kind.kind.pathCriterion?.let { JsonObject(mapOf("path" to it)) } ?: JsonObject(emptyMap()) },
        persistSort = { DetailViewConfig.setSortOption(DetailViewContext.Gallery, it.raw) },
    )
    /** Grouped 1/row feed (iOS `ImagesView(gallery:)` one-column layout). */
    private val imageFeed = ImageFeedGridModel()
    /** iOS `isSelectionMode` / `selectedImageIds` (multi-select + bulk delete). */
    private val selection = ImageSelectionController()

    private fun load() {
        images.onAppear()
        loadGallery()
        // A new cover (`setGalleryCover` from the image viewer) shows in the header at once.
        scope.launch {
            de.letzgo.stashy.data.LibraryEvents.events.collect { event ->
                if (event is de.letzgo.stashy.data.LibraryEvent.GalleryPatched && event.id == galleryId) gallery = gallery?.let(event.patch)
                // Scenes picked in Edit Gallery: the Metadata card shows them at once.
                if (event is de.letzgo.stashy.data.LibraryEvent.GallerySceneLinksChanged && event.galleryId == galleryId) {
                    scope.launch { linkedScenes = runCatching { DetailRepository.galleryScenes(galleryId) }.getOrDefault(linkedScenes) }
                }
            }
        }
    }

    private fun loadGallery() {
        // iOS `hydrateOpenedGalleryIfNeeded` — stubs (no cover) get the full row.
        scope.launch { runCatching { DetailRepository.gallery(galleryId) }.getOrNull()?.let { gallery = it } }
        scope.launch { linkedScenes = runCatching { DetailRepository.galleryScenes(galleryId) }.getOrDefault(linkedScenes) }
    }

    @Composable
    override fun Content() {
        LaunchedEffect(Unit) { if (!started) { started = true; load() } }
        androidx.activity.compose.BackHandler(enabled = selection.isActive) { selection.end() }
        Box(Modifier.fillMaxSize().background(Theme.palette.background)) {
            val columns = (forcedColumns ?: CatalogPrefs.cardColumns(CatalogCardColumnScope.OpenedGallery)).raw
            DetailGrid(
                gridState, { w -> columnsFor(DetailTab.Images, w, columns) }, header = { gallery?.let { HeaderWithCards(it) } },
                // Reordering under a running selection would confuse it.
                onRefresh = if (selection.isActive) null else { { images.refresh(); loadGallery() } }, isBusy = images.list.isLoading,
            ) {
                // iOS: while selecting, 1/row drops the grouped feed for per-image cards.
                if (selection.isActive) selectableImageSection(images.list, selection)
                else imageSection(
                    images.list, useFeed = columns == 1, feedModel = imageFeed, sortRaw = images.sort.raw,
                    gridState = gridState, currentGalleryId = galleryId,
                )
            }
            if (selection.isActive) {
                // iOS `CatalogSelectionChrome`: Select all · Delete · Done.
                DetailTopBar(
                    tr(R.string.arg_selected_count, selection.state.count), emptyList(), null, {},
                    listOf(
                        ChromeSlot(Icons.Filled.SelectAll, tr(R.string.action_select_all)) { selection.selectAll(images.list.items) },
                        ChromeSlot(SF.trash, tr(R.string.action_delete)) { selection.requestDelete() },
                        ChromeSlot(SF.checkmark, tr(R.string.action_done), isActive = true) { selection.end() },
                    ),
                )
            } else {
                // iOS `openedGalleryActions`: Edit (edit mode only) · Select · `galleryDownloadSlot`,
                // all in the top bar, before filter & sort.
                val edit = if (Appearance.isEditModeEnabled && gallery != null) ChromeSlot(SF.pencil, tr(R.string.action_edit_gallery)) { editing = true } else null
                // Selection only exists to delete: none while Settings › Design › Editing hides Delete.
                val select = if (de.letzgo.stashy.data.DeleteActions.isShown) ChromeSlot(SF.checkmarkCircle, tr(R.string.action_select_images)) { selection.begin() } else null
                val download = gallery?.let { imageSetDownloadSlot(it.id, tr(R.string.action_download_gallery)) { showDownloadOptions = true } }
                // iOS bf9d8830: Back · "Images", then the actions, the sort menu and the settings.
                DetailTopBar(
                    gallery?.displayTitle ?: "", listOf(DetailTab.Images), DetailTab.Images, {}, listOfNotNull(edit, select, download),
                    settings = CatalogChromeSlot(SF.sliderHorizontal3, images.isFilterActive || kind.kind != ImageListMediaKind.All, tr(R.string.action_filter_and_sort)) {
                        images.isSheetPresented = true
                    },
                    sort = images,
                )
            }
        }
        ImageDeleteConfirmation(selection, images.list)
        CatalogFilterSortSheet(images, onReset = { kind.kind = ImageListMediaKind.All }) {
            ImageMediaTypeCard(kind.kind) { kind.kind = it; images.applyLive() }
            CardColumnsCard(CatalogCardColumnScope.OpenedGallery, forced = forcedColumns) { ignoreForcedColumns = true }
            ImagesFeedAutoplaySettingsCard()
        }
        val g = gallery
        if (editing && g != null) EditGallerySheet(g, { editing = false }) { gallery = it }
        if (editingPerformers && g != null) EditPerformersSheet(
            g.performers.orEmpty().map { it.id }.toSet(), { DetailRepository.updateGalleryPerformers(g.id, it) },
            { editingPerformers = false },
        ) { picked -> gallery = gallery?.copy(performers = picked) }
        if (editingStudio && g != null) EditStudioSheet(
            g.studio?.id, { DetailRepository.updateGalleryStudio(g.id, it) },
            { editingStudio = false },
        ) { picked -> gallery = gallery?.copy(studio = picked) }
        if (showDownloadOptions && g != null) GalleryDownloadOptionsDialog(g) { showDownloadOptions = false }
    }

    /**
     * Hero header, then the scene detail's Metadata card (full width). The card only shows when
     * the gallery has a studio, performers or linked scenes — or in edit mode, empty, so they can be
     * assigned via its pencil menu.
     */
    @Composable
    private fun HeaderWithCards(g: Gallery) {
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            HeroHeader(g)
            ScenePerformersStudioCard(
                g.date, g.studio, g.performers.orEmpty(), director = null,
                onEditStudio = { editingStudio = true }, onEditPerformers = { editingPerformers = true },
                scenes = linkedScenes,
            )
        }
    }

    /** The gallery cover, else the first loaded image (with its list index and whether it is the cover); null without any picture. */
    private fun heroImage(g: Gallery): Triple<StashImage, Int, Boolean>? {
        val items = images.list.items
        val cover = g.cover?.takeIf { it.paths != null && it.id != null }
        val coverIndex = cover?.id?.let { id -> items.indexOfFirst { it.id == id } } ?: -1
        val image = when {
            coverIndex >= 0 -> items[coverIndex]
            cover != null -> StashImage(id = cover.id!!, paths = cover.paths)
            else -> items.firstOrNull()
        } ?: return null
        return Triple(image, coverIndex, cover != null)
    }

    /**
     * iOS `openedGalleryHeader` merged with the cover hero ([DetailHeroCard]): the cover (thumbnail)
     * blurred as the band backdrop (with the details on it) and center-cropped in the circle on the
     * band edge; tapping band or circle opens the fullscreen viewer. Title and description (three
     * lines, expandable) below. Without a picture, a tinted band and the gallery icon in the circle.
     */
    @Composable
    private fun HeroHeader(g: Gallery) {
        val hero = heroImage(g)
        // A video clip as cover fails to decode as a picture, so it uses the thumbnail.
        val url = hero?.first?.let { img -> (if (img.isVideo) null else img.imageURL) ?: img.thumbnailURL }
        DetailHeroCard(
            title = g.displayTitle,
            items = DetailFormatting.gallery(g, images.list.totalCount),
            description = g.details?.takeIf { it.isNotEmpty() },
            expanded = expanded,
            onToggle = { expanded = !expanded },
            hero = if (hero != null && url != null) {
                val (image, coverIndex, isCover) = hero
                val thumb = image.thumbnailURL
                DetailHero(DetailHero.Style.Cover, thumb ?: url, Color.Black, tr(R.string.action_open_image), { openHero(image, coverIndex, isCover) }) {
                    // 76dp circle: the thumbnail is plenty; full picture only when there is none.
                    SubcomposeAsyncImage(
                        thumb ?: url, g.displayTitle, Modifier.fillMaxSize(), contentScale = ContentScale.Crop, alignment = Alignment.Center,
                        loading = { Box(Modifier.fillMaxSize(), Alignment.Center) { CircularProgressIndicator(Modifier.size(20.dp), color = Color.White.copy(alpha = 0.7f), strokeWidth = 2.dp) } },
                        error = {
                            Box(Modifier.fillMaxSize().background(Color.Gray.copy(alpha = 0.1f)), Alignment.Center) {
                                Icon(photoOnRectangleIcon(), null, tint = StashyColors.appAccent.copy(alpha = 0.5f), modifier = Modifier.size(28.dp))
                            }
                        },
                    )
                }
            } else DetailHero(DetailHero.Style.Cover, null, Color.Black, tr(R.string.action_open_image), null) { HeroPlaceholder(photoOnRectangleIcon()) },
        )
    }

    /** Viewer on the hero picture: inside the loaded list when it is there, else just that picture. */
    private fun openHero(image: StashImage, coverIndex: Int, isCover: Boolean) {
        val list = images.list
        val index = when {
            coverIndex >= 0 -> coverIndex
            !isCover && list.items.isNotEmpty() -> 0
            else -> -1
        }
        if (index >= 0) Nav.push(ImageViewerScreen(list.items, index, onLoadMore = { list.loadMore() }))
        else Nav.push(ImageViewerScreen(listOf(image), 0))
    }
}

/** [imageSection] in selection mode: per-image cards with the selection overlay (iOS `imageCell`). */
private fun LazyGridScope.selectableImageSection(list: PagedList<StashImage>, selection: ImageSelectionController) {
    pagedSection(list, { it.id }, tr(R.string.loading_images), SF.cameraFill, tr(R.string.empty_images_found)) { _, image ->
        SelectableImageCell(selection.state.isSelected(image.id), { selection.toggle(image.id) }) {
            DetailImageCard(image, prefersTitle = true)
        }
    }
}

private fun photoOnRectangleIcon() = de.letzgo.stashy.ui.SF.photoOnRectangle

/**
 * iOS: `EditGallerySheet`. Studio, performers and tags are written as soon as they are picked
 * (like Parent Studio) and reported through [onSaved]; the later Save of title / date / details
 * builds on the current state, so it never drops them. Tags are offered once the gallery's tags
 * are known, so saving never wipes unseen ones. Shared with the Magazin reader's details sheet.
 */
@Composable
internal fun EditGallerySheet(gallery: Gallery, onDismiss: () -> Unit, onSaved: (Gallery) -> Unit) {
    var current by remember(gallery.id) { mutableStateOf(gallery) }
    fun update(next: Gallery) {
        current = next
        onSaved(next)
    }
    var pickingStudio by remember { mutableStateOf(false) }
    var pickingPerformers by remember { mutableStateOf(false) }
    var pickingTags by remember { mutableStateOf(false) }
    var pickingScenes by remember { mutableStateOf(false) }
    /** The gallery's scenes; null while loading (saving before would drop unseen ones), hidden when the fetch failed. */
    var scenes by remember(gallery.id) { mutableStateOf<List<Scene>?>(null) }
    var scenesUnavailable by remember(gallery.id) { mutableStateOf(false) }
    LaunchedEffect(gallery.id) {
        runCatching { DetailRepository.galleryScenes(gallery.id, perPage = -1) }
            .onSuccess { scenes = it }
            .onFailure { scenesUnavailable = true }
    }
    val sections = remember(gallery.id) {
        listOf(
            EditSection(tr(R.string.identity), listOf(
                EditField(tr(R.string.title), gallery.title ?: ""),
                EditField(tr(R.string.date_yyyy_mm_dd), gallery.date ?: "", KeyboardType.Ascii, isDate = true),
            )),
            EditSection(tr(R.string.details), listOf(EditField(tr(R.string.details), gallery.details ?: "", multiline = true))),
        )
    }
    val (title, date) = sections[0].fields
    val details = sections[1].fields[0]
    if (pickingStudio) EditStudioSheet(
        current.studio?.id, { DetailRepository.updateGalleryStudio(gallery.id, it) },
        { pickingStudio = false },
    ) { picked -> update(current.copy(studio = picked)) }
    if (pickingPerformers) EditPerformersSheet(
        current.performers.orEmpty().map { it.id }.toSet(), { DetailRepository.updateGalleryPerformers(gallery.id, it) },
        { pickingPerformers = false },
    ) { picked -> update(current.copy(performers = picked)) }
    if (pickingTags) current.tags?.let { tags ->
        EditTagsSheet(
            tags.map { it.id }.toSet(), { DetailRepository.updateGalleryTags(gallery.id, it) },
            { pickingTags = false }, TagCountContext.Galleries,
        ) { picked -> update(current.copy(tags = picked.map { IdName(it.id, it.name) })) }
    }
    if (pickingScenes) scenes?.let { linked ->
        EditGalleryScenesSheet(gallery.id, linked, { pickingScenes = false }) { picked -> scenes = picked }
    }
    EditEntitySheet(
        title = tr(R.string.action_edit_gallery), sections = sections,
        deleteLabel = tr(R.string.action_delete_gallery), deleteTitle = tr(R.string.action_delete_gallery), entityName = gallery.title ?: "",
        onDismiss = onDismiss,
        onSave = {
            val ok = DetailRepository.updateGallery(gallery.id, title.trimmed, date.optional, details.optional)
            if (ok) {
                onSaved(current.copy(title = title.trimmed, date = date.optional, details = details.optional))
                detailToast(tr(R.string.gallery_updated))
            } else detailToast(tr(R.string.error_update_gallery))
            ok
        },
        onDelete = {
            DetailRepository.deleteGallery(gallery.id)
            detailToast(tr(R.string.gallery_deleted))
            Nav.pop()
        },
        extraSections = {
            Spacer(Modifier.height(20.dp))
            NativeSectionHeader(tr(R.string.studio))
            NativeGroup {
                NativeListItem(current.studio?.name ?: tr(R.string.none), icon = SF.building2, onClick = { pickingStudio = true })
            }
            Spacer(Modifier.height(20.dp))
            NativeSectionHeader(tr(R.string.performers))
            NativeGroup {
                NativeListItem(
                    current.performers.orEmpty().joinToString(", ") { it.name }.ifEmpty { tr(R.string.none) },
                    icon = SF.person2, onClick = { pickingPerformers = true },
                )
            }
            current.tags?.let { tags ->
                Spacer(Modifier.height(20.dp))
                NativeSectionHeader(tr(R.string.tags))
                NativeGroup {
                    NativeListItem(
                        tags.joinToString(", ") { it.name ?: it.title.orEmpty() }.ifEmpty { tr(R.string.none) },
                        icon = SF.tag, onClick = { pickingTags = true },
                    )
                }
            }
            if (!scenesUnavailable) {
                Spacer(Modifier.height(20.dp))
                NativeSectionHeader(tr(R.string.scenes))
                NativeGroup {
                    val linked = scenes
                    if (linked == null) NativeListItem(tr(R.string.loading_ellipsis), icon = SF.film, enabled = false)
                    else NativeListItem(
                        linked.joinToString(", ") { it.displayTitle }.ifEmpty { tr(R.string.none) },
                        icon = SF.film, onClick = { pickingScenes = true },
                    )
                }
            }
        },
    )
}
