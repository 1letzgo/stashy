package de.letzgo.stashy.ui.scene

import de.letzgo.stashy.R
import de.letzgo.stashy.tr
import de.letzgo.stashy.ui.bottomBarContentPadding
import androidx.compose.material.icons.outlined.History
import android.content.res.Configuration
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.platform.LocalLifecycleOwner
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import de.letzgo.stashy.data.TabManager
import de.letzgo.stashy.data.Scene
import de.letzgo.stashy.data.SceneDetailCard
import de.letzgo.stashy.data.SceneDetailLayout
import de.letzgo.stashy.data.SceneDetailLayoutLogic
import de.letzgo.stashy.ui.Appearance
import de.letzgo.stashy.ui.NativeTopBar
import de.letzgo.stashy.data.ServerTaskKind
import de.letzgo.stashy.data.ServerTaskScope
import de.letzgo.stashy.ui.OverflowItem
import de.letzgo.stashy.ui.settings.ServerTaskOptionsScreen
import de.letzgo.stashy.ui.settings.SimpleAlert
import de.letzgo.stashy.ui.NativeConfirmDialog
import de.letzgo.stashy.ui.TopBarAction
import de.letzgo.stashy.ui.TopBarOverflowMenu
import de.letzgo.stashy.ui.IosTypography
import de.letzgo.stashy.ui.Nav
import de.letzgo.stashy.ui.Screen
import de.letzgo.stashy.ui.StashyColors
import de.letzgo.stashy.ui.Theme
import de.letzgo.stashy.ui.Tokens
import de.letzgo.stashy.ui.cardShadow
import de.letzgo.stashy.ui.player.PlayerIcons
import de.letzgo.stashy.ui.player.PlayerMenuItem
import de.letzgo.stashy.ui.player.PlayerWindow
import de.letzgo.stashy.ui.player.ScenePlayerSurface
import de.letzgo.stashy.ui.player.VideoSurface
import de.letzgo.stashy.ui.stashyGlass
import de.letzgo.stashy.ui.tools.downloads.SceneDownloadNavButton
import de.letzgo.stashy.data.tools.AITagSuggestions
import de.letzgo.stashy.data.tools.AITagTarget
import de.letzgo.stashy.data.tools.AITagUpdateEvent
import de.letzgo.stashy.data.tools.SimilarScenes
import kotlinx.coroutines.delay

/**
 * iOS: `SceneDetailView`. [preview] is the list item, shown while the full scene loads;
 * [autoPlay] starts (resuming) playback on open, like iOS `SceneDetailView(scene:autoPlay:)`.
 * The page model lives with the screen object, so a pushed page or another tab can come back
 * to it and resume playback where it left off.
 */
class SceneDetailScreen(
    val sceneId: String,
    val preview: Scene? = null,
    autoPlay: Boolean = false,
    /** Reopened from the mini player (iOS full-screen cover with a minimize chevron). */
    private val openedFromMiniPlayer: Boolean = false,
    /** Opened by a `stashy://` link (ui/DeepLinkRouter.kt). */
    fromLink: Boolean = false,
    /** With [autoPlay]: exact start, also over a running player of this scene (iOS `autoPlayStartAt`). */
    startAt: Double? = null,
) : Screen {
    // Own key when reopened from the bar, opened by a link or at a marker: the same scene's page
    // may already sit in the stack, or still be leaving it (its exit transition composes it with
    // the same key), and its model would never see this page's start.
    override val key = when {
        openedFromMiniPlayer -> "scene-$sceneId-mini-${System.nanoTime()}"
        fromLink -> "scene-$sceneId-link-${System.nanoTime()}"
        startAt != null -> "scene-$sceneId-start-${System.nanoTime()}"
        else -> "scene-$sceneId"
    }
    private val model = SceneDetailModel(preview ?: Scene(id = sceneId), autoPlay, openedFromMiniPlayer = openedFromMiniPlayer, forcedStart = startAt)
    override val hidesTabBar: Boolean get() = model.isFullscreen || PlayerWindow.isInPictureInPicture

    @Composable override fun Content() = SceneDetailContent(model, openedFromMiniPlayer)

    /** A `stashy://` link with a time to this scene while this page is on top (ui/DeepLinkRouter.kt). */
    fun applyLinkStart(seconds: Double) = model.applyLinkStart(seconds)
}

/** Experiment (iOS `phoneLandscapeSideColumn`): a phone in landscape gets the player-left / cards-right layout too. */
private const val PHONE_LANDSCAPE_SIDE_COLUMN = true

private enum class EditSheet { Title, Performers, Studio, Groups, Tags, Galleries }

/**
 * iOS: `SceneDetailView` in `stashyScenePlayerOnly` mode — the scene page's player module 1:1
 * (player card with its marker strip, fullscreen, menus, subtitles / AI captions, add marker,
 * frame tools, PiP) without the rest of the page; hosted by the mini player's Now Playing view.
 * [model] must be created with `playerOnly = true`.
 */
@Composable
fun ScenePlayerModule(model: SceneDetailModel) = SceneDetailContent(model, openedFromMiniPlayer = false, playerOnly = true)

@Composable
private fun SceneDetailContent(model: SceneDetailModel, openedFromMiniPlayer: Boolean, playerOnly: Boolean = false) {
    val p = Theme.palette
    val scene = model.scene
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var sheet by remember { mutableStateOf<EditSheet?>(null) }
    var productionDate by remember(model.scene.id) { mutableStateOf<String?>(null) }
    LaunchedEffect(model.scene.id, de.letzgo.stashy.data.ServerCapabilities.supports032) {
        productionDate = runCatching { de.letzgo.stashy.data.SceneEditing.productionDate(model.scene.id) }.getOrNull()
    }
    PlayerWindow.ObservePictureInPicture()

    DisposableEffect(model) {
        model.onAppear()
        val observer = LifecycleEventObserver { _, e -> if (e == Lifecycle.Event.ON_STOP) model.onStop() }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer); model.onDisappear() }
    }
    // iOS: `Timer.publish(every: 10)` → periodic activity sync.
    LaunchedEffect(model) { while (true) { delay(10_000); model.periodicSync() } }
    LaunchedEffect(model) { de.letzgo.stashy.data.PerformerEvents.events.collect { model.applyPerformerEvent(it) } }
    LaunchedEffect(model) { de.letzgo.stashy.data.LibraryEvents.events.collect { model.applyLibraryEvent(it) } }
    // PiP window closed (not expanded back): stop like iOS ending PiP.
    LaunchedEffect(PlayerWindow.isInPictureInPicture) {
        if (!PlayerWindow.isInPictureInPicture) {
            delay(400)
            if (!lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) model.player?.pause()
        }
    }
    // iOS: `.task(id: SimilarScenesFinder.signature(for: activeScene))` — runs again once the full
    // scene replaces the list version. Results live in the page model, not in the finder.
    LaunchedEffect(SimilarScenes.signature(scene), SimilarScenes.isActive) { if (!playerOnly) model.loadSimilarScenes() }
    // Tag Suggestion writes elsewhere (Reels, bulk "Set on all of performer") patch this scene's tags,
    // like `StashDBViewModel` patches its lists on `SceneTagsUpdated` / `BulkTagsApplied`.
    LaunchedEffect(model) {
        AITagSuggestions.events.collect { event ->
            val current = model.scene
            when (event) {
                is AITagUpdateEvent.TagsUpdated ->
                    if (event.kind == AITagTarget.Kind.Scene && event.entityId == current.id) model.scene = current.copy(tags = event.tags)
                is AITagUpdateEvent.BulkTagsApplied ->
                    if (current.id in event.sceneIds && current.tags.orEmpty().none { it.id == event.tag.id }) {
                        model.scene = current.copy(tags = current.tags.orEmpty() + event.tag)
                    }
            }
        }
    }

    // Fullscreen: immersive, landscape for landscape videos.
    LaunchedEffect(model.isFullscreen) {
        if (model.isFullscreen) {
            PlayerWindow.setImmersive(true)
            val size = model.player?.videoSize ?: scene.files?.firstOrNull()?.let { (it.width ?: 0) to (it.height ?: 0) }
            if (TabManager.playerAutoRotateFullscreen && size != null && size.first > size.second) PlayerWindow.lockLandscape(true, followDeviceOnTurn = true)
        } else {
            PlayerWindow.setImmersive(false)
            PlayerWindow.releaseOrientation()
        }
    }
    BackHandler(enabled = model.isFullscreen && !playerOnly) { model.isFullscreen = false }

    val extraMenuItems: () -> List<PlayerMenuItem> = {
        buildList {
            add(PlayerMenuItem.Separator("extras.section.scene", tr(R.string.scene)))
            // Watch without it counting (play count, history, resume point, watch time) — only
            // while Settings › Playback activity is on; the pause lasts until the app restarts.
            if (de.letzgo.stashy.data.TabManager.tracksPlaybackActivity) {
                val sceneId = model.scene.id
                val counts = sceneId !in de.letzgo.stashy.data.TabManager.activityPausedSceneIds
                add(PlayerMenuItem.Action("extras.countPlayback", tr(R.string.count_this_playback), androidx.compose.material.icons.Icons.Outlined.History, isChecked = counts) {
                    if (counts) de.letzgo.stashy.data.TabManager.activityPausedSceneIds.add(sceneId)
                    else de.letzgo.stashy.data.TabManager.activityPausedSceneIds.remove(sceneId)
                })
            }
            add(PlayerMenuItem.Action("extras.sceneCover", tr(R.string.action_use_frame_as_scene_cover), PlayerIcons.photo, isDisabled = model.isCapturing) { model.showReplaceCoverConfirm = true })
            add(PlayerMenuItem.Action("extras.tagImage", tr(R.string.action_use_frame_as_tag_image), PlayerIcons.tag, isDisabled = model.isCapturing) { model.captureTagImage() })
            de.letzgo.stashy.ui.player.PlaybackFormat.resolutionLabel(model.scene.files?.firstOrNull()?.width, model.scene.files?.firstOrNull()?.height)?.let {
                add(PlayerMenuItem.Separator("extras.section.info"))
                add(PlayerMenuItem.Info("extras.resolution", it, PlayerIcons.video))
            }
        }
    }

    // AI captions keep running in PiP, so their effects sit above the PiP early return.
    SceneAiSubtitlesEffects(model.aiSubtitles, model)

    // Picture in Picture: only the picture.
    val player = model.player
    if (PlayerWindow.isInPictureInPicture && player != null) {
        Box(Modifier.fillMaxSize().background(Color.Black)) { VideoSurface(player, Modifier.fillMaxSize()) }
        return
    }

    // iOS: `fullScreenCover` — the same player, full bleed.
    val fullscreenPlayer: @Composable () -> Unit = {
        if (player != null) Box(Modifier.fillMaxSize().background(Color.Black)) {
            ScenePlayerSurface(
                player = player,
                posterURL = scene.thumbnailURL,
                isMuted = model.isMuted,
                onMutedChange = model::updateMuted,
                onSeek = model::seekTo,
                modifier = Modifier.fillMaxSize(),
                onToggleFullscreen = { model.isFullscreen = false },
                isFullscreen = true,
                markers = scene.timeBarMarkers,
                onAddMarker = if (de.letzgo.stashy.ui.components.canOpenMarkerMenu) model::beginAddMarker else null,
                extraMenuItems = extraMenuItems,
                subtitleMenuExtras = model.aiSubtitles::menuItems,
                onHostSubtitleOff = model.aiSubtitles::turnOffAISubtitles,
                onOptionsMenuClosed = model.aiSubtitles::optionsMenuClosed,
                scrubSprites = model.scrubSprites,
                onRotate = { PlayerWindow.toggleOrientation() },
                onPictureInPicture = { PlayerWindow.enterPictureInPicture(player.videoSize) },
            )
        }
    }

    if (playerOnly) {
        // Only the player card (with its marker strip); the host lays out the rest.
        Box(Modifier.fillMaxWidth()) {
            Column(Modifier.fillMaxWidth().cardShadow().clip(RoundedCornerShape(Tokens.Radius.card)).background(p.secondaryBackground)) {
                SceneVideoPlayerCard(model, extraMenuItems)
            }
        }
        // The host is a sheet: fullscreen gets its own full-window dialog.
        if (model.isFullscreen && player != null) androidx.compose.ui.window.Dialog(
            onDismissRequest = { model.isFullscreen = false },
            properties = androidx.compose.ui.window.DialogProperties(usePlatformDefaultWidth = false, decorFitsSystemWindows = false),
        ) {
            val dialogView = androidx.compose.ui.platform.LocalView.current
            androidx.compose.runtime.SideEffect {
                (dialogView.parent as? androidx.compose.ui.window.DialogWindowProvider)?.window?.let(PlayerWindow::makeDialogImmersive)
            }
            fullscreenPlayer()
        }
    } else Box(Modifier.fillMaxSize().background(p.background)) {
        val landscape = LocalConfiguration.current.orientation == Configuration.ORIENTATION_LANDSCAPE
        Column(Modifier.fillMaxSize()) {
            SceneDetailNavBar(model, openedFromMiniPlayer) { sheet = EditSheet.Title }
            BoxWithConstraints(Modifier.fillMaxWidth().weight(1f)) {
                // From the page's own container, never the device type (iOS `usesSideInfoColumn`).
                val sideColumn = maxWidth > maxHeight && (maxWidth >= 900.dp || PHONE_LANDSCAPE_SIDE_COLUMN)
                val pinned = model.isPlaybackStarted && player != null && !landscape && !sideColumn
                // A plain card, rebuilt when it changes place (portrait, pinned, side column). It was
                // `movableContentOf`, but moving it inside this BoxWithConstraints subcomposition (a
                // rotation while playing: pinned → side column) crashed Compose with an
                // IllegalStateException. Nothing is lost by the rebuild: the player lives in the
                // model and `VideoSurface` hands the picture to the new TextureView.
                val playerCard: @Composable () -> Unit = {
                    Column(Modifier.fillMaxWidth().cardShadow().clip(RoundedCornerShape(Tokens.Radius.card)).background(p.secondaryBackground)) {
                        SceneVideoPlayerCard(model, extraMenuItems)
                    }
                }
                // Settings › Design › Scene View: card order and visibility (applies live). In
                // landscape adjacent half-width cards (Groups, Tags) share a row.
                @Composable
                fun card(c: SceneDetailCard, modifier: Modifier) {
                    when (c) {
                        SceneDetailCard.Details -> SceneCardContainer(modifier.fillMaxWidth()) { SceneMetadataCard(model, productionDate) { sheet = EditSheet.Title } }
                        SceneDetailCard.Heatmap -> if (scene.interactive == true && scene.hasFunscript) {
                            SceneHeatmapCard(
                                scene.heatmapURL, scene.sceneDuration ?: 0.0, model.currentPlaybackTime,
                                onSeek = model::seekTo, onSeekCommit = model::commitScrub, onScrubStateChange = model::updateScrubbing,
                            )
                        }
                        // stashy+ — hides itself when Similar Scenes is off or nothing is similar.
                        SceneDetailCard.SimilarScenes -> SceneSimilarScenesCard(model.similarScenes, model.isLoadingSimilarScenes)
                        // Metadata — hides itself without studio, performers, director and galleries (unless edit mode is on).
                        SceneDetailCard.PerformersStudio -> ScenePerformersStudioCard(
                            scene.date, scene.studio, scene.performers, scene.normalizedDirector,
                            onEditStudio = { sheet = EditSheet.Studio }, onEditPerformers = { sheet = EditSheet.Performers },
                            galleries = scene.galleries.orEmpty(), onEditGalleries = { sheet = EditSheet.Galleries },
                        )
                        SceneDetailCard.Groups -> SceneGroupsCard(scene.groups.orEmpty(), { sheet = EditSheet.Groups }, modifier)
                        SceneDetailCard.Tags -> SceneTagsCard(scene.tags, model.isTagsExpanded, { model.isTagsExpanded = !model.isTagsExpanded }, { sheet = EditSheet.Tags }, modifier)
                    }
                }
                if (sideColumn) {
                    // Player left, every card in one column right that scrolls on its own (iOS `sideInfoColumns`).
                    val total = (maxWidth - 32.dp - 12.dp).coerceAtLeast(0.dp)
                    val third = minOf(maxOf(320.dp, total / 3), total / 2)
                    val pictureWidth = (maxHeight - 32.dp).coerceAtLeast(0.dp) * 16f / 9f
                    val mainWidth = minOf(total - third, pictureWidth).coerceAtLeast(0.dp)
                    val sideWidth = (total - mainWidth).coerceAtLeast(0.dp)
                    Row(Modifier.fillMaxSize().padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        // Scrolls only when the marker strip under the picture does not fit.
                        Column(Modifier.width(mainWidth).fillMaxHeight().verticalScroll(rememberScrollState()).padding(vertical = 16.dp)) { playerCard() }
                        Column(
                            Modifier.width(sideWidth).fillMaxHeight().verticalScroll(rememberScrollState())
                                .padding(top = 16.dp, bottom = 16.dp + bottomBarContentPadding()),
                            verticalArrangement = Arrangement.spacedBy(12.dp),
                        ) {
                            SceneDetailLayoutLogic.rows(SceneDetailLayout.order, SceneDetailLayout.hidden, false).forEach { row -> card(row[0], Modifier) }
                        }
                    }
                } else Column(Modifier.fillMaxSize()) {
                    if (pinned) Box(Modifier.padding(start = 16.dp, end = 16.dp, top = 16.dp)) { playerCard() }
                    Column(
                        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
                            .padding(start = 16.dp, end = 16.dp, top = if (pinned) 12.dp else 16.dp, bottom = bottomBarContentPadding()),
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        if (!pinned) playerCard()
                        SceneDetailLayoutLogic.rows(SceneDetailLayout.order, SceneDetailLayout.hidden, landscape).forEach { row ->
                            if (row.size == 1) card(row[0], Modifier)
                            else Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) { row.forEach { card(it, Modifier.weight(1f)) } }
                        }
                    }
                }
            }
        }

        if (model.isFullscreen && player != null) fullscreenPlayer()

    }

    // Sheets and alerts (iOS `SceneDetailAlertModifier`, `ScenePlayerExtrasSheetsModifier`).
    when (sheet) {
        EditSheet.Title -> EditSceneTitleSheet(scene, { sheet = null }, productionDate, { productionDate = it }, { model.applyEdit(model.scene.copy(code = it)) }) { t, d -> model.applyEdit(model.scene.copy(title = t, details = d)) }
        EditSheet.Performers -> EditPerformersSheet(scene, { sheet = null }) { model.applyEdit(model.scene.copy(performers = it)) }
        EditSheet.Studio -> EditStudioSheet(scene, { sheet = null }) { model.applyEdit(model.scene.copy(studio = it)) }
        EditSheet.Groups -> EditGroupsSheet(scene, { sheet = null }) { model.applyEdit(model.scene.copy(groups = it)) }
        EditSheet.Tags -> EditTagsSheet(scene, { sheet = null }) { model.applyEdit(model.scene.copy(tags = it)) }
        EditSheet.Galleries -> EditGalleriesSheet(scene, { sheet = null }) { model.applyEdit(model.scene.copy(galleries = it)) }
        null -> {}
    }
    if (model.showAddMarker) AddMarkerSheet(scene, model.capturedMarkerTime, model.capturedMarkerFrame, { model.showAddMarker = false; model.capturedMarkerFrame = null }, hostPlayer = model.player) { model.refreshDetails() }
    model.tagImageDataURL?.let { url -> SetTagImageFromFrameSheet(url, scene.tags.orEmpty()) { model.tagImageDataURL = null } }
    if (model.showReplaceCoverConfirm) NativeConfirmDialog(
        tr(R.string.confirm_replace_scene_cover), tr(R.string.hint_current_video_frame_will_replace),
        onDismiss = { model.showReplaceCoverConfirm = false }, confirmLabel = tr(R.string.action_replace), destructive = true,
    ) { model.showReplaceCoverConfirm = false; model.captureAndSetSceneCover() }
    if (model.showDeleteConfirmation) NativeConfirmDialog(
        // The file of a part stays.
        tr(if (scene.part != null) R.string.confirm_delete_scene else R.string.confirm_really_delete_scene_and_files),
        tr(if (scene.part != null) R.string.hint_are_you_sure_you_want else R.string.hint_scene_arg_and_all_associated, scene.displayTitle),
        onDismiss = { model.showDeleteConfirmation = false }, confirmLabel = tr(R.string.action_delete), destructive = true,
    ) { model.showDeleteConfirmation = false; model.deleteSceneWithFiles { Nav.pop() } }
    model.rescanError?.let { SimpleAlert(tr(R.string.rescan), it) { model.rescanError = null } }
}

/**
 * iOS: `sceneDetailNavBar` (`StashyDetailTopBar(trailingSlots: sceneActionSlots)`: Back ·
 * Identify · download state · Delete) as a native Material top app bar: back arrow · scene title ·
 * Identify (no StashID yet; spinner while running) · download state · "⋮" overflow with
 * Edit title & details (only in edit mode), Rescan, Generate (options page for this scene) and
 * Delete (confirmation).
 */
@Composable
private fun SceneDetailNavBar(model: SceneDetailModel, openedFromMiniPlayer: Boolean, onEditTitle: () -> Unit) {
    NativeTopBar(model.scene.displayTitle) {
        // iOS: the cover's "chevron.down" — leaving hands a playing video back to the mini player.
        if (openedFromMiniPlayer) TopBarAction(de.letzgo.stashy.ui.SF.chevronDown, tr(R.string.minimize)) { Nav.pop() }
        val canEdit = de.letzgo.stashy.data.ServerAccess.canEdit
        if (!model.scene.hasStashID && canEdit) {
            TopBarAction(PlayerIcons.identify, tr(R.string.action_identify_scene), busy = model.isIdentifying) { model.identify() }
        }
        // stashy+ and switched on: the watchlist belongs to the mini player.
        if (de.letzgo.stashy.ui.player.MiniPlayerStore.isEnabled) {
            val listed = de.letzgo.stashy.data.WatchlistStore.contains(model.scene.id)
            TopBarAction(
                if (listed) de.letzgo.stashy.ui.player.WatchlistIcons.listed else de.letzgo.stashy.ui.player.WatchlistIcons.add,
                if (listed) tr(R.string.action_remove_from_watchlist) else tr(R.string.action_add_to_watchlist),
                tint = if (listed) Appearance.tint else null,
            ) {
                de.letzgo.stashy.data.WatchlistStore.toggle(model.scene)
                SceneToast.show(
                    if (listed) tr(R.string.removed_from_watchlist) else tr(R.string.added_to_watchlist),
                    if (listed) de.letzgo.stashy.ui.player.WatchlistIcons.removed else de.letzgo.stashy.ui.player.WatchlistIcons.listed,
                    SceneToast.Style.Success,
                )
            }
        }
        // iOS `sceneDownloadNavButton`: green check · progress ring · "Save scene" (stashy+ gate on tap).
        SceneDownloadNavButton(model.scene)
        // Delete sits in the overflow like everywhere else (opens the confirmation), unless
        // Settings › Design › Editing hides it.
        val showsDelete = de.letzgo.stashy.data.DeleteActions.isShownForScenes
        // Everything in here needs the editor role: no menu for a viewer.
        if (canEdit) TopBarOverflowMenu { dismiss ->
            if (Appearance.isEditModeEnabled) OverflowItem(tr(R.string.action_edit_title_and_details), de.letzgo.stashy.ui.SF.pencil, dismiss, onClick = onEditTitle)
            OverflowItem(tr(R.string.rescan), de.letzgo.stashy.ui.SF.arrowClockwise, dismiss, enabled = !model.isStartingRescan) { model.rescan() }
            OverflowItem(tr(R.string.action_generate), de.letzgo.stashy.ui.SF.wand, dismiss) {
                Nav.push(ServerTaskOptionsScreen(ServerTaskKind.Generate, ServerTaskScope.OneScene(model.scene.id, model.scene.displayTitle)))
            }
            if (showsDelete) OverflowItem(tr(R.string.action_delete_scene), PlayerIcons.trash, dismiss, color = StashyColors.systemRed) { model.showDeleteConfirmation = true }
        }
    }
}
