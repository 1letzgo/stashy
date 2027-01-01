package de.letzgo.stashy.ui.catalog

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.bottomBarContentPadding
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import de.letzgo.stashy.data.CatalogCardColumnScope
import de.letzgo.stashy.data.CatalogCardColumns
import de.letzgo.stashy.data.CatalogPrefs
import de.letzgo.stashy.data.FilterMode
import de.letzgo.stashy.data.Gallery
import de.letzgo.stashy.data.Performer
import de.letzgo.stashy.data.CatalogCardBadge
import de.letzgo.stashy.data.PerformerBadgeType
import de.letzgo.stashy.data.SceneMarker
import de.letzgo.stashy.data.StashGroup
import de.letzgo.stashy.data.StashImage
import de.letzgo.stashy.data.Studio
import de.letzgo.stashy.data.Tag
import de.letzgo.stashy.data.adaptiveColumnCount
import de.letzgo.stashy.ui.Nav
import de.letzgo.stashy.ui.SF
import de.letzgo.stashy.ui.components.GalleryCard
import de.letzgo.stashy.ui.components.GroupCard
import de.letzgo.stashy.ui.components.ImageCard
import de.letzgo.stashy.ui.components.MarkerCard
import de.letzgo.stashy.ui.components.PerformerCard
import de.letzgo.stashy.ui.components.StudioCard
import de.letzgo.stashy.ui.components.TagCard
import de.letzgo.stashy.ui.detail.GalleryDetailScreen
import de.letzgo.stashy.ui.detail.GroupDetailScreen
import de.letzgo.stashy.ui.detail.ImageViewerScreen
import de.letzgo.stashy.ui.detail.PerformerDetailScreen
import de.letzgo.stashy.ui.detail.StudioDetailScreen
import de.letzgo.stashy.ui.detail.TagDetailScreen
import de.letzgo.stashy.ui.filter.CardColumnsCard
import de.letzgo.stashy.ui.filter.CatalogFilterSortSheet
import de.letzgo.stashy.ui.filter.ImageListMediaKind
import de.letzgo.stashy.ui.filter.ImageMediaTypeCard
import de.letzgo.stashy.ui.filter.ImagesFeedAutoplaySettingsCard
import de.letzgo.stashy.ui.filter.bleedHorizontally
import de.letzgo.stashy.ui.noRippleClickable
import de.letzgo.stashy.ui.scene.SceneDetailScreen
import kotlinx.serialization.json.JsonObject

/** Poster grids: ideal card width 220, 2…8 columns (iOS `DesignTokens.Grid.adaptiveColumns`). */
private val posterColumns: (Float) -> Int = { adaptiveColumnCount(it) }

/** iOS: `PerformersView` — 9:12 cards, count pill follows the sort. */
@Composable
fun PerformersCatalog() {
    val c = rememberCatalogController<Performer>(FilterMode.Performers)
    PerformersList(c)
}

@Composable
fun PerformersList(c: CatalogController<Performer>, topPadding: androidx.compose.ui.unit.Dp = catalogTopPadding()) {
    CatalogScaffold(
        c, CatalogTexts(tr(R.string.loading_performers), SF.person3, tr(R.string.empty_performers_found), tr(R.string.action_load_performers)),
        CatalogSlots(), posterColumns, { it.id }, topPadding, gridKey = c.listResetToken,
    ) { _, performer ->
        PerformerCard(performer, badgeType = PerformerBadgeType.forSort(c.sort), onClick = { Nav.push(PerformerDetailScreen(performer.id, performer)) })
    }
    CatalogFilterSortSheet(c)
}

/** iOS: `StudiosView` — logo cards, 100 per page. */
@Composable
fun StudiosCatalog() {
    val c = rememberCatalogController<Studio>(FilterMode.Studios)
    StudiosList(c)
}

@Composable
fun StudiosList(c: CatalogController<Studio>, topPadding: androidx.compose.ui.unit.Dp = catalogTopPadding()) {
    // "Hide sub-studios" is an app setting: the list refetches when it changes (not on first composition).
    val hidesSubStudios = de.letzgo.stashy.data.StudioCountsStore.hideSubStudios
    var seenHide by androidx.compose.runtime.remember { mutableStateOf(hidesSubStudios) }
    LaunchedEffect(hidesSubStudios) { if (hidesSubStudios != seenHide) { seenHide = hidesSubStudios; c.refetch() } }
    // "Include sub-studio content" changes the order of a list sorted by scene count.
    val includesContent = de.letzgo.stashy.data.StudioCountsStore.includeSubStudios
    var seenInclude by androidx.compose.runtime.remember { mutableStateOf(includesContent) }
    LaunchedEffect(includesContent) {
        if (includesContent != seenInclude) {
            seenInclude = includesContent
            if (c.sort.field == "scenes_count") c.refetch()
        }
    }
    CatalogScaffold(
        c, CatalogTexts(tr(R.string.loading_studios), SF.building2, tr(R.string.empty_studios_found), tr(R.string.action_load_studios)),
        CatalogSlots(), posterColumns, { it.id }, topPadding, gridKey = c.listResetToken,
    ) { _, studio ->
        StudioCard(studio, badge = CatalogCardBadge.forSort(c.sort), onClick = { Nav.push(StudioDetailScreen(studio.id, studio)) })
    }
    CatalogFilterSortSheet(c) { de.letzgo.stashy.ui.filter.SubStudioOptionsCard(showsHide = true) }
}

/** iOS: `TagsView`. */
@Composable
fun TagsCatalog() {
    val c = rememberCatalogController<Tag>(FilterMode.Tags)
    TagsList(c)
}

@Composable
fun TagsList(c: CatalogController<Tag>, topPadding: androidx.compose.ui.unit.Dp = catalogTopPadding()) {
    // "Hide sub-tags" / "Include sub-tag content" are app settings: the list refetches when
    // they change (not on first composition); the cards' counts and the scene count order follow.
    val hidesSubTags = de.letzgo.stashy.data.TagHierarchyStore.hideSubTags
    var seenHide by androidx.compose.runtime.remember { mutableStateOf(hidesSubTags) }
    LaunchedEffect(hidesSubTags) { if (hidesSubTags != seenHide) { seenHide = hidesSubTags; c.refetch() } }
    val includesContent = de.letzgo.stashy.data.TagHierarchyStore.includeSubTagContent
    var seenInclude by androidx.compose.runtime.remember { mutableStateOf(includesContent) }
    LaunchedEffect(includesContent) { if (includesContent != seenInclude) { seenInclude = includesContent; c.refetch() } }
    CatalogScaffold(
        c, CatalogTexts(tr(R.string.loading_tags), SF.tag, tr(R.string.empty_tags_found), tr(R.string.action_load_tags)),
        CatalogSlots(), posterColumns, { it.id }, topPadding, gridKey = c.listResetToken,
    ) { _, tag ->
        TagCard(tag, badge = CatalogCardBadge.forSort(c.sort), onClick = { Nav.push(TagDetailScreen(tag.id, tag)) })
    }
    CatalogFilterSortSheet(c) { de.letzgo.stashy.ui.filter.SubTagOptionsCard(showsHide = true) }
}

/** iOS: `GroupsView` (CatalogsView.swift) — sorting via the filter & sort sheet (sort menu, no local presets). */
@Composable
fun GroupsCatalog() {
    val c = rememberCatalogController<StashGroup>(FilterMode.Groups)
    CatalogScaffold(
        c, CatalogTexts(tr(R.string.loading_groups), SF.rectangleStackFill, tr(R.string.empty_groups_found), tr(R.string.action_load_groups)),
        CatalogSlots(), posterColumns, { it.id }, gridKey = c.listResetToken,
    ) { _, group ->
        GroupCard(group, badge = CatalogCardBadge.forSort(c.sort), onClick = { Nav.push(GroupDetailScreen(group.id, group)) })
    }
    CatalogFilterSortSheet(c)
}

/** iOS: `MarkersView` — 16:9 marker cards; tap opens the scene at the marker time. */
@Composable
fun MarkersCatalog() {
    val c = rememberCatalogController<SceneMarker>(FilterMode.SceneMarkers)
    var markerToDelete by remember { mutableStateOf<SceneMarker?>(null) }
    var markerToEdit by remember { mutableStateOf<SceneMarker?>(null) }
    CatalogScaffold(
        c, CatalogTexts(tr(R.string.loading_markers), SF.bookmarkFill, tr(R.string.empty_markers_found), tr(R.string.action_load_markers)),
        CatalogSlots(), posterColumns, { it.id }, gridKey = c.listResetToken,
    ) { _, marker ->
        // iOS: the card's context menu with "Edit Marker" and "Delete Marker".
        var menuOpen by remember(marker.id) { mutableStateOf(false) }
        Box {
            MarkerCard(marker, onLongClick = if (de.letzgo.stashy.ui.components.canOpenMarkerMenu) ({ menuOpen = true }) else null, onClick = {
                // The marker's time is the page's explicit start: it wins over the resume point
                // (also at 0 s) and over a mini player that still runs this scene elsewhere.
                marker.scene?.let { scene -> Nav.push(SceneDetailScreen(scene.id, scene.copy(resumeTime = marker.seconds), autoPlay = true, startAt = marker.seconds)) }
            })
            de.letzgo.stashy.ui.components.MarkerMenu(menuOpen, onDismiss = { menuOpen = false }, onEdit = { markerToEdit = marker }) { markerToDelete = marker }
        }
    }
    de.letzgo.stashy.ui.components.MarkerDeleteConfirm(markerToDelete) { markerToDelete = null }
    de.letzgo.stashy.ui.components.MarkerEditSheet(markerToEdit) { markerToEdit = null }
    CatalogFilterSortSheet(c)
}

/** iOS: `GalleriesView` — 1/2 per row (Settings), 16:9 or square cards. */
@Composable
fun GalleriesCatalog() {
    val c = rememberCatalogController<Gallery>(FilterMode.Galleries)
    GalleriesList(c, CatalogCardColumnScope.Galleries)
}

@Composable
fun GalleriesList(
    c: CatalogController<Gallery>,
    columnScope: CatalogCardColumnScope,
    topPadding: androidx.compose.ui.unit.Dp = catalogTopPadding(),
    /** Another screen's card on the same list (Magazin); defaults to opening the gallery. */
    card: @Composable (Gallery, Float) -> Unit = { gallery, aspectRatio ->
        GalleryCard(gallery, aspectRatio = aspectRatio, onClick = { Nav.push(GalleryDetailScreen(gallery.id, gallery)) })
    },
    /** Replaces the Settings card columns (Magazin); gets the grid width. */
    columns: ((Float) -> Int)? = null,
) {
    val cols = CatalogPrefs.cardColumns(columnScope)
    CatalogScaffold(
        c, CatalogTexts(tr(R.string.loading_galleries), SF.photoStack, tr(R.string.empty_galleries_found), tr(R.string.action_reload)),
        CatalogSlots(),
        columns = columns ?: { cols.columnCount(it) }, itemKey = { it.id }, topPadding = topPadding, gridKey = cols to c.listResetToken,
    ) { _, gallery ->
        card(gallery, cols.cardAspectRatio)
    }
    CatalogFilterSortSheet(c)
}

/** Images "Type" chip state per controller (iOS `DetailLinkedImagesFilterModel.liveFilterMediaKind`). */
class ImageMediaKindHolder { var kind by mutableStateOf(ImageListMediaKind.All) }

/**
 * iOS: `ImagesView` (catalog root) — 1/2 per row (Settings): square cards at 2/row, the grouped
 * image feed at 1/row ([ImageFeedList]: sets, header with performers / studio / date, rating +
 * O-counter, tags, thumb strip, muted clip autoplay); "Type" (Any / Image / Video) and the feed
 * autoplay switch in the sheet; tap opens the full-screen viewer.
 */
@Composable
fun ImagesCatalog() {
    val holder = androidx.compose.runtime.remember { imagesKindHolder }
    val c = rememberCatalogController<StashImage>(FilterMode.Images) { scope ->
        CatalogController(FilterMode.Images, scope, extraLive = { holder.kind.pathCriterion?.let { JsonObject(mapOf("path" to it)) } ?: JsonObject(emptyMap()) })
    }
    ImagesList(c, holder, CatalogCardColumnScope.Images)
}

private val imagesKindHolder = ImageMediaKindHolder()

@Composable
fun ImagesList(c: CatalogController<StashImage>, holder: ImageMediaKindHolder, columnScope: CatalogCardColumnScope, topPadding: androidx.compose.ui.unit.Dp = catalogTopPadding()) {
    val cols = CatalogPrefs.cardColumns(columnScope)
    // iOS `isSelectionMode` / `selectedImageIds` (ImagesView multi-select).
    val selection = androidx.compose.runtime.remember { ImageSelectionController() }
    androidx.activity.compose.BackHandler(enabled = selection.isActive) { selection.end() }
    CatalogScaffold(
        c, CatalogTexts(tr(R.string.loading_images), SF.photo, tr(R.string.empty_images_found), tr(R.string.action_reload)),
        // No Settings button: the quick bar's pinned settings button opens the sheet.
        CatalogSlots(
            // Selection only exists to delete: no Select while Settings › Design › Editing hides Delete.
            contextual = if (de.letzgo.stashy.data.DeleteActions.isShown) CatalogChromeSlot(SF.checkmarkCircle, false, tr(R.string.action_select_images)) { selection.begin() } else null,
            selection = CatalogSelectionChrome(
                isActive = selection.isActive,
                count = selection.state.count,
                isDeleting = selection.isDeleting,
                onDone = { selection.end() },
                onSelectAll = { selection.selectAll(c.list.items) },
                onDelete = { selection.requestDelete() },
            ),
        ),
        columns = { cols.columnCount(it) }, itemKey = { it.id }, topPadding = topPadding, gridKey = cols to c.listResetToken,
        // iOS `usesOneColumnFeedLayout`: 1/row is the grouped feed, not a grid of cards —
        // except while selecting, where every image is its own selectable card.
        listBody = if (cols == CatalogCardColumns.One && !selection.isActive) { top ->
            ImageFeedList(
                images = c.list.items,
                sortRaw = c.sort.raw,
                isLoading = c.list.isLoading,
                onLoadMore = { c.list.loadMore() },
                contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = top, bottom = bottomBarContentPadding()),
                onImageUpdated = { updated -> c.list.patch { if (it.id == updated.id) updated else it } },
                // The quick bar is pinned above the list by CatalogScaffold.
                header = {
                    if (c.search.isNotEmpty()) Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) { SearchClearChip(c.search, { c.search = "" }) }
                },
            )
        } else null,
    ) { index, image ->
        if (selection.isActive) {
            SelectableImageCell(selection.state.isSelected(image.id), { selection.toggle(image.id) }) {
                ImageCard(image, aspectRatio = 1f)
            }
        } else {
            ImageCard(image, aspectRatio = 1f, onClick = { Nav.push(ImageViewerScreen(c.list.items.toList(), index)) })
        }
    }
    ImageDeleteConfirmation(selection, c.list)
    CatalogFilterSortSheet(c, onReset = { holder.kind = ImageListMediaKind.All }) {
        ImageMediaTypeCard(holder.kind) { holder.kind = it; c.applyLive() }
        CardColumnsCard(columnScope)
        ImagesFeedAutoplaySettingsCard()
    }
}
