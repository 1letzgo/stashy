//
//  SceneDetailView.swift
//  stashy
//
//  Created by Daniel Goletz on 29.09.25.
//

#if !os(tvOS)
import SwiftUI
import AVFoundation
import WebKit
import Combine
import Translation

struct SceneDetailView: View {
    let scene: Scene
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @State private var activeScene: Scene
    // `@StateObject`: als `@ObservedObject` mit Inline-Initializer entstand bei jedem
    // Neuaufbau der Struct ein weiteres 12k-Zeilen-ViewModel samt Observern.
    @StateObject private var viewModel = StashDBViewModel()
    @ObservedObject var handyManager = HandyManager.shared
    @ObservedObject var buttplugManager = ButtplugManager.shared
    @ObservedObject var loveSpouseManager = LoveSpouseManager.shared
    @ObservedObject private var stashSyncManager = StashSyncManager.shared
    
    @ObservedObject private var downloadManager = DownloadManager.shared
    #if !os(tvOS)
    @ObservedObject private var watchlist = WatchlistStore.shared
    @ObservedObject private var stashyPlus = StashyPlusManager.shared
    @ObservedObject private var miniPlayerSettings = TabManager.shared
    #endif
    /// Card order / visibility from Settings › Scene View — observed so changes apply live.
    @ObservedObject private var sceneDetailLayout = SceneDetailLayoutManager.shared
    @StateObject private var subtitleController = SubtitleController()
    @StateObject private var transcriptionController = SceneLiveTranscriptionController()
    @StateObject private var captionTranslator = SceneCaptionTranslator()
    /// Sonderfunktionen im "…"-Menü des Players — geteilt von Inline-Karte und Fullscreen.
    @StateObject private var extrasController = ScenePlayerExtrasController()
    
    let autoPlay: Bool
    /// With `autoPlay`: start at the beginning instead of the saved position (Home hero's Play).
    let autoPlayFromStart: Bool
    /// With `autoPlay`: start exactly here (`stashy://` links, a tapped marker in Markers, Search
    /// or a Feeds marker's title), also when the page takes over a
    /// running engine of the same scene from the mini player, which otherwise keeps its position.
    let autoPlayStartAt: Double?

    init(scene: Scene, autoPlay: Bool = false, autoPlayFromStart: Bool = false, autoPlayStartAt: Double? = nil) {
        self.scene = scene
        self.autoPlay = autoPlay
        self.autoPlayFromStart = autoPlayFromStart
        self.autoPlayStartAt = autoPlayStartAt
        _activeScene = State(initialValue: scene)
    }
    /// The one player. Non-nil from the first `startPlayback` until teardown.
    @State private var aetherEngine: AetherSceneEngine?
    @State private var showDeleteWithFilesConfirmation = false
    /// Settings › Design › Editing › Show Delete Button.
    @DeleteActionsShown(deletesFiles: true) private var showsDeleteActions
    @State private var isDeleting = false
    @State private var isIdentifying = false
    @State private var isStartingRescan = false
    @State private var rescanError: String?
    @State private var showingGenerateSheet = false
    @Environment(\.stashyDismiss) var dismiss
    @Environment(\.stashyPresentedFromMiniPlayer) private var presentedFromMiniPlayer
    @Environment(\.stashyScenePlayerOnly) private var playerOnly
    @Environment(\.stashySceneDetailInColumn) private var isInColumn
    /// Taken back from a paused mini player: keep it paused instead of autoplaying.
    @State private var adoptedPaused = false
    /// This page in `ScenePageRegistry` (external links act on the scene page in front).
    @State private var pageToken = UUID()
    /// `autoPlayStartAt` is used once: coming back to the page (from a pushed page, another tab,
    /// the mini player) never jumps to the link's time again.
    @State private var linkStartConsumed = false
    @EnvironmentObject var coordinator: NavigationCoordinator

    @State private var isHeaderExpanded = false
    @State private var isTagsExpanded = false
    @State private var isFullscreen = false
    @State private var isPlaybackStarted = false
    /// Delayed autoplay / resume start; cancelled on disappear so a quick pop never starts playback.
    @State private var pendingStart = PendingStartBox()
    @State private var tagsTotalHeight: CGFloat = 0
    @State private var isMuted = ScenePlayerMute.initialValue()
    @State private var hasAddedPlay = false
    /// Seconds actually watched on this page — what "Count as played" measures. Resume
    /// position and seeks add nothing.
    @State private var playCountClock = PlayCountWatchClock()
    /// Set when the page is left while the video plays (another tab, a pushed page). The engine
    /// is torn down then, so coming back starts it again at the position it had.
    @State private var resumeOnReturn: (wasPlaying: Bool, position: Double)?
    /// Stash's scrubber sprite sheet for this scene — the scrub preview's first source. Held
    /// here so the sheet is fetched once and both the inline player and fullscreen share it.
    @State private var scrubSprites: SceneScrubSprites?
    /// The transcode-fallback toast is shown once per screen, not once per rung.
    @State private var didAnnounceTranscodeFallback = false
    @State private var showingAddMarkerSheet = false
    /// The marker whose Delete was picked in the marker strip's context menu (confirmation open).
    @State private var markerToDelete: SceneMarker?
    /// The marker whose Edit was picked there (its sheet is open).
    @State private var markerToEdit: SceneMarker?
    /// Own flag for the fullscreen cover: a sheet must be presented from the cover's content,
    /// and sharing `showingAddMarkerSheet` would also fire the covered detail's sheet.
    @State private var showingFullscreenAddMarkerSheet = false
    /// Similar Scenes for the scene on this page (see `loadSimilarScenes`).
    @State private var similarScenes: [Scene] = []
    @State private var isLoadingSimilarScenes = false
    @State private var capturedMarkerTime: Double = 0
    @State private var playbackSpeed: Double = 1.0
    /// The playing position for the heatmap. Never read it in this view's body: each tick would
    /// redraw the whole page, and menus opened from it flicker and lose their taps.
    @State private var playhead = ScenePlayhead()
    @State private var playbackActivityTracker = ScenePlaybackActivityTracker()
    /// True while the user is actively dragging the heatmap scrubber. Used to
    /// suppress redundant work (sync restarts, play-state side-effects) during
    /// high-frequency seeks.
    @State private var isScrubbing: Bool = false
    /// Coalesces scrub seeks on the engine: one in-flight seek, latest target wins.
    @State private var pendingAetherSeek: Double?
    @State private var aetherSeekInFlight = false
    
    // Preview Video State
    @State private var isPreviewing = false
    @State private var isPressing = false
    @State private var hasInitializedDevices = false


    @Environment(\.verticalSizeClass) var verticalSizeClass

    /// Shared detail chrome. The top bar holds only Back, so Identify, Watchlist, Download and
    /// the … menu (Rescan, Generate, Delete) sit at its right edge; no floating bar.
    private var sceneDetailChromeConfig: StashyDetailChromeConfig {
        StashyDetailChromeConfig(listSlots: nil, insetSpacing: 0)
    }

    private var sceneActionSlots: [CatalogChromeSlot] {
        var actions: [CatalogChromeSlot] = []
        if !activeScene.hasStashID, ServerAccess.current.canEdit {
            actions.append(CatalogChromeSlot(
                systemImage: isIdentifying ? "hourglass" : "person.crop.square.filled.and.at.rectangle",
                isActive: isIdentifying,
                accessibilityLabel: isIdentifying ? tr("identifying") : tr("action_identify_scene")
            ) {
                guard !isIdentifying else { return }
                startSceneIdentify()
            })
        }
        #if !os(tvOS)
        // Watchlist (mini player on, stashy+): in the bar, not on the cover.
        if stashyPlus.isUnlocked, miniPlayerSettings.isMiniPlayerEnabled {
            let listed = watchlist.contains(activeScene.id)
            actions.append(CatalogChromeSlot(
                systemImage: listed ? "text.badge.checkmark" : "text.badge.plus",
                isActive: listed,
                accessibilityLabel: listed ? tr("action_remove_from_watchlist") : tr("action_add_to_watchlist")
            ) {
                HapticManager.light()
                watchlist.toggle(activeScene)
                ToastManager.shared.show(
                    listed ? tr("removed_from_watchlist") : tr("added_to_watchlist"),
                    icon: listed ? "text.badge.minus" : "text.badge.checkmark",
                    style: .success
                )
            })
        }
        #endif
        if downloadManager.isDownloaded(id: activeScene.id) {
            actions.append(CatalogChromeSlot(systemImage: "checkmark.circle.fill", accessibilityLabel: tr("downloaded"), tint: .green) {})
        } else if let active = downloadManager.activeDownloads[activeScene.id], !active.failed {
            actions.append(CatalogChromeSlot(systemImage: "arrow.down.circle.dotted", isActive: true, accessibilityLabel: tr("downloading")) {})
        } else if ServerAccess.current.canDownload {
            actions.append(CatalogChromeSlot(systemImage: "arrow.down.doc", accessibilityLabel: tr("action_download_scene")) {
                HapticManager.light()
                downloadManager.downloadScene(activeScene)
            })
        }
        guard ServerAccess.current.canEdit || showsDeleteActions else { return actions }
        // Rarely used, so in one menu: a fifth circle would not fit beside Back on a small iPhone.
        actions.append(CatalogChromeSlot(
            systemImage: isStartingRescan ? "hourglass" : "ellipsis",
            isActive: isStartingRescan,
            accessibilityLabel: tr("more"),
            menuContent: AnyView(moreMenu),
            menuKey: "\(ServerAccess.current.canEdit)|\(showsDeleteActions)|\(isStartingRescan)"
        ) {})
        return actions
    }

    @ViewBuilder
    private var moreMenu: some View {
        if ServerAccess.current.canEdit {
            Button(action: startRescan) {
                Label(tr("rescan"), systemImage: "arrow.clockwise")
            }
            .disabled(isStartingRescan)
            Button {
                showingGenerateSheet = true
            } label: {
                Label(tr("action_generate"), systemImage: "wand.and.stars")
            }
        }
        if showsDeleteActions {
            Divider()
            Button(role: .destructive) {
                showDeleteWithFilesConfirmation = true
            } label: {
                Label(tr("action_delete_scene"), systemImage: "trash")
            }
        }
    }

    /// Reads this scene's files again on the server.
    private func startRescan() {
        guard !isStartingRescan else { return }
        HapticManager.light()
        isStartingRescan = true
        let sceneID = activeScene.id
        Task {
            let result = await viewModel.rescanScene(id: sceneID)
            isStartingRescan = false
            if result.ok {
                ToastManager.shared.show(tr("hint_added_to_servers_job_queue"), icon: "checkmark.circle", style: .success)
            } else {
                rescanError = result.error ?? tr("hint_server_did_not_start_task")
            }
        }
    }

    /// Back (Close when opened from the mini player) and the scene's actions at the right.
    private var sceneDetailNavBar: some View {
        StashyDetailTopBar(
            backTitle: presentedFromMiniPlayer || isInColumn ? tr("action_close") : tr("back"),
            backIcon: presentedFromMiniPlayer || isInColumn ? "xmark" : "chevron.left",
            trailingSlots: sceneActionSlots,
            onBack: { dismiss() }
        )
    }


    private func startSceneIdentify() {
        HapticManager.light()
        isIdentifying = true
        viewModel.triggerIdentify(sceneIDs: [activeScene.id]) { success, message, jobId in
            DispatchQueue.main.async {
                guard success else {
                    self.isIdentifying = false
                    ToastManager.shared.show(message, icon: "exclamationmark.triangle", style: .error)
                    return
                }

                guard let jobId, !jobId.isEmpty else {
                    // Started but no job id to track — stop spinner after short feedback.
                    self.isIdentifying = false
                    ToastManager.shared.show(message, icon: "checkmark.circle", style: .success)
                    return
                }

                self.viewModel.waitForJob(id: jobId) { jobSuccess, jobMessage in
                    DispatchQueue.main.async {
                        self.refreshSceneDetailsAfterIdentify(jobSuccess: jobSuccess, fallbackMessage: jobMessage)
                    }
                }
            }
        }
    }

    private func refreshSceneDetailsAfterIdentify(jobSuccess: Bool, fallbackMessage: String) {
        viewModel.fetchSceneDetails(sceneId: activeScene.id) { updatedScene in
            DispatchQueue.main.async {
                if let updated = updatedScene {
                    let preservedResumeTime = self.activeScene.resumeTime
                    var newScene = updated
                    if let resTime = preservedResumeTime, resTime > 0 {
                        newScene = newScene.withResumeTime(resTime)
                    }
                    newScene = newScene.withUpdatedAt(Scene.newerUpdatedAt(newScene.updatedAt, self.activeScene.updatedAt))
                    self.activeScene = newScene
                    self.activeScene.postListMetadataUpdated()

                    if jobSuccess {
                        // Identify usually replaces the cover, but the cache key strips the
                        // timestamp — so bust like "Set as cover" does: the cache drops the
                        // stale screenshot, loaders refetch, lists patch their thumbnails.
                        let bust = String(Int(Date().timeIntervalSince1970 * 1000))
                        self.activeScene = self.activeScene.withUpdatedAt(bust)
                        NotificationCenter.default.post(
                            name: NSNotification.Name("SceneCoverUpdated"),
                            object: nil,
                            userInfo: [
                                "sceneId": self.activeScene.id,
                                "updatedAt": bust,
                                "screenshotPath": self.activeScene.paths?.screenshot as Any
                            ]
                        )
                    }
                }

                self.isIdentifying = false

                if !jobSuccess {
                    ToastManager.shared.show(fallbackMessage, icon: "exclamationmark.triangle", style: .error)
                } else if self.activeScene.hasStashID {
                    ToastManager.shared.show(tr("scene_identified"), icon: "checkmark.circle", style: .success)
                } else {
                    ToastManager.shared.show(tr("action_identify_finished_no_match"), icon: "info.circle", style: .info)
                }
            }
        }
    }


    // Extracted main content to use modular components
    /// Pinned while a started player sits in portrait. Landscape keeps it in the scroll
    /// content: there the picture already takes most of the height, and a pinned card would
    /// leave a sliver for everything else.
    private var isPlayerPinned: Bool {
        #if os(macOS)
        // A Mac window is landscape: pinned, the 16:9 card had to share the height with the
        // scroll view and shrank to a small box. In the scroll content it stays full width,
        // exactly like the cover.
        return false
        #else
        isPlaybackStarted && aetherEngine != nil && verticalSizeClass != .compact
        #endif
    }

    /// One instance, used pinned above the scroll area or inside it.
    private var playerCardView: some View {
        VStack(spacing: 0) {
                SceneVideoPlayerCard(
                    activeScene: $activeScene,
                    aetherEngine: aetherEngine,
                    isPlaybackStarted: $isPlaybackStarted,
                    isFullscreen: $isFullscreen,
                    isPreviewing: $isPreviewing,
                    isMuted: $isMuted,
                    onAddMarker: ServerAccess.current.canEdit ? {
                        capturedMarkerTime = aetherEngine?.currentTime ?? 0
                        showingAddMarkerSheet = true
                    } : nil,
                    onEditMarker: { markerToEdit = $0 },
                    onDeleteMarker: { markerToDelete = $0 },
                    subtitleController: subtitleController,
                    transcriptionController: transcriptionController,
                    extrasController: extrasController,
                    onSeek: { seconds in seekTo(seconds) },
                    onMarkFinished: { markAsFinished() },
                    onStartPlayback: { resume in startPlayback(resume: resume) }
                )
        }
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
        .cardShadow()
    }

    private var mainContentView: some View {
        // The reader sits *outside* the ScrollView, so it reports the space available to the
        // view rather than the width its own content ended up needing.
        GeometryReader { proxy in
        if let fold = proxy.foldRegion, fold.isVertical {
            foldedColumns(proxy: proxy, fold: fold)
        } else if usesSideInfoColumn(proxy.size) {
            sideInfoColumns(proxy: proxy)
        } else {
        VStack(spacing: 12) {
            // Pinned only while the player runs: then it keeps its place at the top and the
            // page scrolls underneath. On the cover it scrolls along, as before. The swap
            // between the two places is not animated — SwiftUI slid the cover down and out
            // of the page on the way.
            if isPlayerPinned {
                // An explicit width: left to the stack, the 16:9 card shares the height with
                // the scroll view and shrinks to a small box on a wide screen (iPad). Full
                // width, unless the picture would then take more than 60 % of the height.
                let pinnedWidth = max(0, min(proxy.size.width - 32, proxy.size.height * 0.6 * 16 / 9))
                playerCardView
                    .frame(width: pinnedWidth)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)
                    .padding(.top, 16)
            }

            ScrollView {
            VStack(spacing: 12) {
                if !isPlayerPinned {
                    playerCardView
                }
                if verticalSizeClass == .compact {
                    // Landscape: full-width cards span the row; adjacent half-width cards
                    // (Groups, Tags) pair up side by side in the user's order.
                    ForEach(landscapeCardRows, id: \.self) { row in
                        if row.count == 2 {
                            HStack(alignment: .top, spacing: 12) {
                                sceneCard(row[0])
                                    .frame(maxWidth: .infinity, alignment: .top)
                                sceneCard(row[1])
                                    .frame(maxWidth: .infinity, alignment: .top)
                            }
                        } else if let card = row.first {
                            sceneCard(card)
                        }
                    }
                } else {
                    // Portrait: single column in the user's order.
                    ForEach(renderedCards) { card in
                        sceneCard(card)
                    }
                }
            }
            .padding(.horizontal, 16)
            // Pinned, the card above already carries the gap under the chrome; unpinned the
            // player is the first element and needs it here.
            .padding(.top, isPlayerPinned ? 0 : 16)
            .padding(.bottom, 16)
            // Pins the content to the viewport width. Without this a single unbreakable
            // string (long file-name title, URL in the details) grows the scroll content
            // sideways, and the horizontal drag then pans the cards instead of triggering
            // the interactive back gesture. `containerRelativeFrame` looked right but
            // reported half the width in landscape, where the size class turns regular.
            .frame(width: proxy.size.width)
            }
        }
        .animation(nil, value: isPlayerPinned)
        }
        }
    }

    /// Experiment: an iPhone in landscape gets the same side-by-side page as a wide iPad.
    /// Off, it keeps the scrolling page with paired card rows.
    private var phoneLandscapeSideColumn: Bool { true }

    /// A landscape container: there a full-width picture takes the whole page, so the
    /// player stays on the left and the cards sit beside it. A wide one (iPad held
    /// sideways) always, a phone in landscape (compact height) as an experiment. From the
    /// view's own size, never the idiom.
    private func usesSideInfoColumn(_ size: CGSize) -> Bool {
        #if os(iOS)
        guard size.width > size.height else { return false }
        if verticalSizeClass == .compact { return phoneLandscapeSideColumn && !playerOnly }
        return size.width >= 900
        #else
        return false
        #endif
    }

    /// The player stays put on the left; every card sits in a column on the right and
    /// scrolls there. The column takes about a third of the width; where the height is
    /// short (phone) the picture is sized to fit it and the column gets the rest.
    private func sideInfoColumns(proxy: GeometryProxy) -> some View {
        let spacing: CGFloat = 12
        let total = max(0, proxy.size.width - 32 - spacing)
        let third = min(max(320, total / 3), total / 2)
        // The picture must fit the height (16 pt above and below it).
        let pictureWidth = max(0, proxy.size.height - 32) * 16 / 9
        let mainWidth = max(0, min(total - third, pictureWidth))
        let sideWidth = max(0, total - mainWidth)
        return HStack(alignment: .top, spacing: spacing) {
            // Scrolls only when the marker strip under the picture does not fit.
            ScrollView {
                playerCardView
                    .frame(width: mainWidth)
                    .padding(.vertical, 16)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(width: mainWidth)

            ScrollView {
                VStack(spacing: 12) {
                    ForEach(renderedCards) { card in
                        sceneCard(card)
                    }
                }
                .padding(.vertical, 16)
                .frame(width: sideWidth)
            }
            .frame(width: sideWidth)
        }
        .padding(.horizontal, 16)
        .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
    }

    /// Open iPhone Duo: player and the first card left of the fold, the other cards right of it,
    /// so the picture never lies on the fold and neither column has to share the height.
    private func foldedColumns(proxy: GeometryProxy, fold: FoldRegion) -> some View {
        let cards = renderedCards
        return HStack(spacing: fold.frame.width) {
            ScrollView {
                VStack(spacing: 12) {
                    playerCardView
                    if let first = cards.first { sceneCard(first) }
                }
                .padding(.vertical, 16)
                .padding(.leading, 16)
                .padding(.trailing, 8)
            }
            .frame(width: max(0, fold.frame.minX))

            ScrollView {
                VStack(spacing: 12) {
                    ForEach(cards.dropFirst()) { card in
                        sceneCard(card)
                    }
                }
                .padding(.vertical, 16)
                .padding(.leading, 8)
                .padding(.trailing, 16)
            }
            .frame(width: max(0, proxy.size.width - fold.frame.maxX))
        }
        .frame(width: proxy.size.width, alignment: .leading)
    }



    @ViewBuilder
    private var chromedContent: some View {
        if playerOnly {
            playerCardView
        } else {
            mainContentView
                .applyAppBackground()
                .stashyDetailChrome(sceneDetailChromeConfig) {
                    sceneDetailNavBar
                }
        }
    }

    var body: some View {
        chromedContent
            .modifier(SceneDetailAlertModifier(
                showDeleteConfirmation: $showDeleteWithFilesConfirmation,
                showingAddMarkerSheet: $showingAddMarkerSheet,
                showingGenerateSheet: $showingGenerateSheet,
                rescanError: $rescanError,
                title: activeScene.displayTitle ?? tr("unknown_title"),
                capturedMarkerTime: capturedMarkerTime,
                sceneId: activeScene.id,
                sceneTagIds: Set((activeScene.tags ?? []).map(\.id)),
                videoSource: MarkerVideoSource(scene: activeScene),
                aetherEngine: aetherEngine,
                viewModel: viewModel,
                onRefresh: refreshSceneDetails,
                onDelete: deleteSceneWithFiles
            ))
            .modifier(lifecycleModifier)
            .dismissOnAppLock { isFullscreen = false }
            .markerDeleteAlert($markerToDelete, viewModel: viewModel, sceneId: activeScene.id)
            .markerEditSheet($markerToEdit, scene: activeScene, hostEngine: aetherEngine, viewModel: viewModel)
            // New times of a marker of this scene, edited here or anywhere else.
            .onReceive(NotificationCenter.default.publisher(for: .sceneMarkerUpdated)) { note in
                guard let change = SceneMarkerTimesChange(note),
                      let markers = activeScene.sceneMarkers.flatMap(change.applied(to:)) else { return }
                activeScene = activeScene.withSceneMarkers(markers)
            }
            // A marker of this scene deleted here or anywhere else: the strip and the time bar
            // drop it without a reload.
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SceneMarkerDeleted"))) { note in
                guard let markerId = note.userInfo?["markerId"] as? String,
                      let markers = activeScene.sceneMarkers,
                      markers.contains(where: { $0.id == markerId }) else { return }
                activeScene = activeScene.withSceneMarkers(markers.filter { $0.id != markerId })
            }
            // Scenes of a gallery edited (Edit Gallery › Scenes): this scene was added or removed,
            // so its Galleries card reloads.
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("GallerySceneLinksChanged"))) { note in
                guard !playerOnly, let ids = note.userInfo?["sceneIds"] as? [String], ids.contains(activeScene.id) else { return }
                refreshSceneDetails()
            }
            // Deleted elsewhere (from its page opened out of Now Playing, Feeds, …): this copy of
            // the page has nothing left to show. The page that deleted it closes itself.
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("SceneDeleted"))) { note in
                guard !isDeleting, !playerOnly,
                      let sceneId = note.userInfo?["sceneId"] as? String, sceneId == activeScene.id else { return }
                isDeleting = true
                aetherEngine?.stop()
                aetherEngine = nil
                dismiss()
            }
            // A `stashy://` link with a time to this scene while this page is in front: it stays
            // and plays from there (`StashyLinkRoute.inPlace`).
            .onReceive(NotificationCenter.default.publisher(for: .stashyLinkStartInPlace)) { note in
                guard !playerOnly, let token = note.userInfo?["token"] as? UUID, token == pageToken,
                      let start = note.userInfo?["start"] as? Double else { return }
                applyLinkStart(start)
            }
            .fullScreenCover(isPresented: $isFullscreen) {
                fullscreenPlayer
            }
            .onAppear {
                configureExtrasController()
                refreshScrubSprites()
            }
            .onChange(of: activeScene.id) { _, _ in refreshScrubSprites() }
            .onChange(of: aetherEngine.map(ObjectIdentifier.init)) { _, _ in
                configureExtrasController()
            }
            .onChange(of: isFullscreen) { _, value in
                extrasController.isFullscreenActive = value
            }
            .onChange(of: playbackSpeed) { _, speed in
                aetherEngine?.rate = Float(speed)
            }
            // `TranslationSession` lives as long as the view carrying `translationTask`, and the
            // system download sheet is presented from it — so it sits on the detail root rather
            // than the player card, which is rebuilt around fullscreen transitions. A zero-sized
            // background host cannot present that sheet.
            .translationTask(captionTranslator.configuration) { session in
                await captionTranslator.run(session: session)
            }
            .onAppear {
                captionTranslator.onTranslated = { [weak transcriptionController] cueID, text in
                    transcriptionController?.applyTranslation(cueID: cueID, text: text)
                }
            }
            // Similar Scenes is loaded by the detail view for the scene it is showing, not by the
            // card for itself. Keyed on the metadata, so it runs again once `fetchSceneDetails`
            // replaces the slim list version of the scene with the full one.
            // The results are this page's own `@State`: the shared finder only computes and
            // caches. A shared published list was cleared by the page being left, which wiped
            // the pushed scene's results and left the original empty on the way back.
            .task(id: SimilarScenesFinder.signature(for: activeScene)) {
                await loadSimilarScenes()
            }
    }

    private func loadSimilarScenes() async {
        let finder = SimilarScenesFinder.shared
        guard finder.isActive else {
            similarScenes = []
            isLoadingSimilarScenes = false
            return
        }
        let requested = activeScene
        // Only spin when nothing is on screen yet; a refresh with fuller metadata keeps the
        // current row until the new one is in.
        if similarScenes.isEmpty { isLoadingSimilarScenes = true }
        let found = await finder.similarScenes(for: requested)
        // Not gated on cancellation: the finder caches the answer, and a page that was
        // covered by a pushed scene should still hold it when it comes back.
        guard SimilarScenesFinder.signature(for: activeScene) == SimilarScenesFinder.signature(for: requested)
        else { return }
        similarScenes = found
        isLoadingSimilarScenes = false
    }

    /// Own fullscreen presentation: the same engine, rebound to a full-bleed surface.
    /// The inline card drops its surface while this is up, so only one view ever hosts the
    /// engine's layer.
    @ViewBuilder
    private var fullscreenPlayer: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let aether = aetherEngine {
                AetherSceneSurface(
                    engine: aether,
                    posterURL: activeScene.thumbnailURL,
                    isMuted: $isMuted,
                    onSeek: { seconds in seekTo(seconds) },
                    liveCaptionText: subtitleController.isLiveCaptionsActive
                        ? subtitleController.currentText
                        : "",
                    onToggleFullscreen: { isFullscreen = false },
                    isFullscreen: true,
                    markers: activeScene.timeBarMarkers,
                    onAddMarker: ServerAccess.current.canEdit ? {
                        capturedMarkerTime = aetherEngine?.currentTime ?? 0
                        showingFullscreenAddMarkerSheet = true
                    } : nil,
                    extraMenuItems: { extrasController.menuItems() },
                    subtitleMenuExtras: { extrasController.aiSubtitleMenuItems() },
                    onHostSubtitleOff: { extrasController.turnOffAISubtitles() },
                    onOptionsMenuClosed: { extrasController.optionsMenuClosed() },
                    scrubSprites: scrubSprites
                )
                // Only the black backdrop bleeds under the notch and home indicator; the
                // surface (and with it the transport) stays inside the safe area so every
                // control is reachable.
            }
        }
        // The cover stays on screen under the landscape form sheet, and every keyboard frame
        // would re-lay it out (safe-area churn -> surface geometry -> engine layer). A video
        // player never avoids the keyboard.
        .ignoresSafeArea(.keyboard)
        .scenePlayerExtrasSheets(controller: extrasController, scope: .fullscreen)
        .statusBarHidden(true)
        .onDisappear { AetherSceneSurface.releaseOrientationOverride() }
        .sheet(isPresented: $showingFullscreenAddMarkerSheet) {
            AddMarkerSheet(
                sceneId: activeScene.id,
                sceneTitle: activeScene.displayTitle ?? tr("unknown_title"),
                sceneTagIds: Set((activeScene.tags ?? []).map(\.id)),
                seconds: capturedMarkerTime,
                videoSource: MarkerVideoSource(scene: activeScene),
                aetherEngine: aetherEngine,
                viewModel: viewModel
            ) { _ in
                showingFullscreenAddMarkerSheet = false
                refreshSceneDetails()
            }
        }
        // No `onKeyPress` here: the key handlers on the cover sat in the keyboard event chain
        // of the add-marker sheet and froze the app in landscape as soon as the keyboard
        // came up. (The ±15 s arrow-key skip for hardware keyboards went with it.)
    }

    /// Rebuilt whenever the scene changes; nil when the server has no sprites for it, and the
    /// preview then falls back to decoding frames.
    private func refreshScrubSprites() {
        scrubSprites = SceneScrubSprites(vttPath: activeScene.paths?.vtt, spritePath: activeScene.paths?.sprite)
    }

    private func configureExtrasController() {
        #if canImport(AetherEngine)
        extrasController.configure(
            scene: $activeScene,
            engine: aetherEngine,
            viewModel: viewModel,
            subtitleController: subtitleController,
            transcriptionController: transcriptionController,
            captionTranslator: captionTranslator
        )
        #else
        extrasController.configure(
            scene: $activeScene,
            viewModel: viewModel,
            subtitleController: subtitleController,
            transcriptionController: transcriptionController,
            captionTranslator: captionTranslator
        )
        #endif
    }

    private var lifecycleModifier: SceneDetailLifecycleModifier {
        SceneDetailLifecycleModifier(
            sceneId: activeScene.id,
            isMuted: $isMuted,
            aetherEngine: aetherEngine,
            onAppear: handleOnAppear,
            onDisappear: handleOnDisappear,
            onPeriodicSync: handlePeriodicSync,
            onRefreshMarkers: refreshSceneDetails,
            onInitialSync: initialSync,
            onEnsureAetherAnalysis: ensureAetherVideoAnalysis,
            onPauseForFeeds: handlePauseForFeeds,
            handyManager: handyManager,
            buttplugManager: buttplugManager,
            loveSpouseManager: loveSpouseManager
        )
    }


    /// Analysis rides the engine's native-route player item plus its decoded PCM tap; on the
    /// software route there is no item and this is a no-op.
    private func ensureAetherVideoAnalysis() {
        #if canImport(AetherEngine)
        guard let aether = aetherEngine else { return }
        AetherMotionAnalysis.ensure(engine: aether)
        #endif
    }

    private func initialSync() {
        guard let aether = aetherEngine, StashSyncManager.shared.isActive else { return }
        ensureAetherVideoAnalysis()

        if aether.isPlaying {
            let currentTime = aether.currentTime
            AppLog.debug("🎬 SceneDetail: Executing initial StashSync play at \(currentTime)s")
            if handyManager.isStashSyncMode { handyManager.play(at: currentTime) }
            if buttplugManager.isStashSyncMode { buttplugManager.play(at: currentTime) }
            if loveSpouseManager.isStashSyncMode { loveSpouseManager.play(at: currentTime) }
        }
    }

    private func refreshSceneDetails() {
        viewModel.fetchSceneDetails(sceneId: activeScene.id) { updatedScene in
            if let updated = updatedScene {
                DispatchQueue.main.async {
                    let preservedResumeTime = self.activeScene.resumeTime
                    var newScene = updated
                    if let resTime = preservedResumeTime, resTime > 0 {
                        newScene = newScene.withResumeTime(resTime)
                    }
                    newScene = newScene.withUpdatedAt(Scene.newerUpdatedAt(newScene.updatedAt, self.activeScene.updatedAt))
                    self.activeScene = newScene
                    self.configureSubtitles()
                }
            }
        }
    }

    private func handleOnAppear() {
        AppLog.debug("🔍 Scene Detail: ID=\(activeScene.id), PlayCount=\(activeScene.playCount ?? -1)")
        isFullscreen = false
        // The scene page in front, for `stashy://` links (Now Playing's player-only page is none).
        if !playerOnly { ScenePageRegistry.register(pageToken, sceneId: activeScene.id) }
        
        // Reset all SYNC states only on very first appear - WE WANT MANUAL ACTIVATION
        if !hasInitializedDevices {
            handyManager.isSyncing = false
            handyManager.isStashSyncMode = false
            buttplugManager.isStashSyncMode = false
            buttplugManager.isSyncing = false
            loveSpouseManager.isStashSyncMode = false
            loveSpouseManager.isSyncing = false
            hasInitializedDevices = true
        }
        
        if activeScene.performers.isEmpty || (activeScene.tags?.isEmpty ?? true) || activeScene.groups == nil || activeScene.sceneMarkers == nil || activeScene.captions == nil {
            viewModel.fetchSceneDetails(sceneId: activeScene.id) { updatedScene in
                if let updated = updatedScene {
                    DispatchQueue.main.async {
                        let preservedResumeTime = self.activeScene.resumeTime
                        var newScene = updated
                        if let resTime = preservedResumeTime, resTime > 0 {
                            newScene = newScene.withResumeTime(resTime)
                        }
                        newScene = newScene.withUpdatedAt(Scene.newerUpdatedAt(newScene.updatedAt, self.activeScene.updatedAt))
                        self.activeScene = newScene
                        self.configureSubtitles()
                    }
                }
            }
        } else {
            configureSubtitles()
        }
        
        // The mini player runs this scene (left it earlier, or reopened from the bar): play on
        // in the page with the same engine, no cover and no reload. Not when scenes play in
        // Now Playing: the bar keeps it.
        if !isPlaybackStarted, miniPlayerShowsThisScene, !playsInNowPlaying {
            resumeOnReturn = nil
            // A link's start time still wins over the bar's position (once).
            startPlayback(resume: false, forcedStart: takeLinkStart())
            return
        }

        // Back from another tab or a pushed page: the video played when it was left, so it plays
        // on from the same spot instead of waiting on the cover.
        if let pending = resumeOnReturn {
            resumeOnReturn = nil
            if pending.position > 1 {
                activeScene = activeScene.withResumeTime(pending.position)
            }
            if pending.wasPlaying {
                scheduleStart(resume: true)
            }
            return
        }

        // Removed automatic setupScene to enforce manual activation unless explicitly requested via autoPlay
        if autoPlay {
            scheduleStart(resume: !autoPlayFromStart, forcedStart: takeLinkStart())
        }
    }

    /// The link's start time, the first time it is asked for; nil afterwards and without one.
    private func takeLinkStart() -> Double? {
        guard autoPlay, !linkStartConsumed, let start = autoPlayStartAt else { return nil }
        linkStartConsumed = true
        return start
    }

    /// A link with a time to this page while it is in front: seek and play there, or start
    /// there. It replaces whatever start this page still had pending.
    private func applyLinkStart(_ start: Double) {
        pendingStart.item?.cancel()
        pendingStart.item = nil
        linkStartConsumed = true
        resumeOnReturn = nil
        activeScene = activeScene.withResumeTime(start)
        if isPlaybackStarted, aetherEngine != nil {
            seekTo(start)
        } else {
            startPlayback(resume: true, forcedStart: start)
        }
    }

    private func configureSubtitles() {
        // Stash's VTT captions are external subtitle tracks on the engine, with their own cue
        // pipeline. The controller is still attached, because live captions share its
        // display channel.
        guard let aether = aetherEngine else { return }
        subtitleController.attach(aether: aether)
    }

    /// Feeds took over the screen. A playing scene goes to the mini player first: paused, the
    /// later disappear would stop it instead, and the bar stayed gone after leaving Feeds.
    private func handlePauseForFeeds() {
        #if !os(tvOS)
        if let aether = aetherEngine, isPlaybackStarted, aether.isPlaying, !isFullscreen,
           MiniPlayerStore.shared.isEnabled {
            finishDisappearTeardown()
            MiniPlayerStore.shared.session?.engine.pause()
            return
        }
        #endif
        aetherEngine?.pause()
    }

    private func scheduleStart(resume: Bool, forcedStart: Double? = nil) {
        pendingStart.item?.cancel()
        let item = DispatchWorkItem { [pendingStart] in
            pendingStart.item = nil
            if !isPlaybackStarted { startPlayback(resume: resume, forcedStart: forcedStart) }
        }
        pendingStart.item = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: item)
    }

    private func handleOnDisappear() {
        pendingStart.item?.cancel()
        pendingStart.item = nil
        if isDeleting {
            ScenePageRegistry.unregister(pageToken)
            // The scene is gone: nothing to resume or hand to the mini player.
            aetherEngine?.stop()
            aetherEngine = nil
            stopPreview()
            return
        }

        stopPreview()

        // Fullscreen presentation can fire onDisappear before `isFullscreen` flips.
        // Defer teardown so we don't kill live CC / pause while entering fullscreen.
        DispatchQueue.main.async {
            self.finishDisappearTeardown()
        }
    }

    private func finishDisappearTeardown() {
        // Its own fullscreen player only covers the page; it is still the one in front.
        if !isFullscreen || isDeleting { ScenePageRegistry.unregister(pageToken) }
        if isDeleting { return }

        // Always persist resume/play duration, including when this view only
        // disappears because native fullscreen hid it.
        persistPlaybackActivity(stopTracking: !isFullscreen)

        if isFullscreen { return }

        activeScene.postListMetadataUpdated()

        if let aether = aetherEngine, isPlaybackStarted {
            resumeOnReturn = (aether.isPlaying, aether.currentTime)
        }
        // A playing scene moves to the mini player instead of stopping.
        let handOffEngine: AetherSceneEngine? = {
            #if !os(tvOS)
            guard let aether = aetherEngine, isPlaybackStarted, aether.isPlaying || playerOnly,
                  MiniPlayerStore.shared.isEnabled else { return nil }
            return aether
            #else
            return nil
            #endif
        }()
        if handOffEngine == nil { aetherEngine?.pause() }
        StashSyncManager.shared.stop()
        if handyManager.isSyncing || handyManager.isStashSyncMode { handyManager.pause() }
        if buttplugManager.isConnected { buttplugManager.stop() }
        if loveSpouseManager.isConnected { loveSpouseManager.stop() }
        subtitleController.detach()
        captionTranslator.deactivate()
        // Releases this session's share of the engine audio tap (`stopSession`), so the
        // AI Motion teardown below can close it for good.
        Task { await transcriptionController.disable() }
        AetherMotionAnalysis.teardown(engine: aetherEngine)
        #if !os(tvOS)
        if let handOffEngine {
            MiniPlayerStore.shared.adopt(scene: activeScene, engine: handOffEngine, playRegistered: hasAddedPlay)
        } else {
            // Stopped here, not handed over: nothing to bring back on the next launch.
            if isPlaybackStarted { MiniPlayerStore.shared.forgetLastSession(sceneId: activeScene.id) }
            aetherEngine?.stop()
        }
        #else
        // `@State` release is not deterministic, so the engine is torn down explicitly.
        aetherEngine?.stop()
        #endif
        aetherEngine = nil
        // The player surface has no engine behind it any more; show the cover until return.
        isPlaybackStarted = false
    }

    private func persistPlaybackActivity(stopTracking: Bool) {
        if let aether = aetherEngine {
            let currentTime = aether.currentTime
            let duration = aether.duration > 0 ? aether.duration : (activeScene.sceneDuration ?? 0)
            if currentTime.isFinite, currentTime >= 0 {
                playbackActivityTracker.setPosition(currentTime: currentTime, duration: duration)
            }
        }
        ensurePlaybackActivityConfigured()
        if stopTracking {
            playbackActivityTracker.stop()
        } else {
            playbackActivityTracker.flush()
        }
    }

    private func handlePeriodicSync() {
        if isDeleting { return }
        if let aether = aetherEngine {
            guard aether.isPlaying else { return }
            let currentTime = aether.currentTime
            let duration = aether.duration > 0 ? aether.duration : (activeScene.sceneDuration ?? 0)
            playbackActivityTracker.setPosition(currentTime: currentTime, duration: duration)
            ensurePlaybackActivityConfigured()
            playbackActivityTracker.start()
            creditPlayIfWatchedEnough()
        }
    }

    private func ensurePlaybackActivityConfigured() {
        let sceneId = activeScene.id
        let vm = viewModel
        playbackActivityTracker.updatesResumeTime = true
        playbackActivityTracker.onSave = { resumeTime, playDuration in
            vm.updateSceneResumeTime(
                sceneId: sceneId,
                resumeTime: resumeTime,
                playDuration: playDuration
            ) { success in
                guard success, let resumeTime else { return }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(
                        name: NSNotification.Name("SceneResumeTimeUpdated"),
                        object: nil,
                        userInfo: ["sceneId": sceneId, "resumeTime": resumeTime]
                    )
                }
            }
        }
    }

    // MARK: - Card layout (Settings › Scene View)

    /// Whether a card has anything to show for this scene, independent of the user's layout.
    /// Similar Scenes hides itself, so it always counts as present here.
    private func hasContent(_ card: SceneDetailCard) -> Bool {
        switch card {
        case .heatmap:
            let isStashSyncActive = handyManager.isStashSyncMode || buttplugManager.isStashSyncMode || loveSpouseManager.isStashSyncMode
            return activeScene.interactive == true && activeScene.funscriptURL != nil && !isStashSyncActive
        case .aiMotion:
            return stashSyncManager.isSyncing
        case .performersStudio:
            return showsPerformersStudioCard
        case .details, .similarScenes, .groups, .tags:
            return true
        }
    }

    /// The user's order minus hidden cards and cards with nothing to show.
    private var renderedCards: [SceneDetailCard] {
        sceneDetailLayout.visibleCards.filter(hasContent)
    }

    /// Landscape rows: adjacent half-width cards pair up, everything else takes a full row.
    private var landscapeCardRows: [[SceneDetailCard]] {
        var rows: [[SceneDetailCard]] = []
        var pending: SceneDetailCard?
        for card in renderedCards {
            if card.isHalfWidthInLandscape {
                if let first = pending {
                    rows.append([first, card])
                    pending = nil
                } else {
                    pending = card
                }
            } else {
                if let first = pending {
                    rows.append([first])
                    pending = nil
                }
                rows.append([card])
            }
        }
        if let first = pending { rows.append([first]) }
        return rows
    }

    @ViewBuilder
    private func sceneCard(_ card: SceneDetailCard) -> some View {
        switch card {
        case .details:
            VStack(spacing: 0) {
                SceneDetailMetadataCard(
                    activeScene: $activeScene,
                    aetherEngine: aetherEngine,
                    isHeaderExpanded: $isHeaderExpanded,
                    showingAddMarkerSheet: $showingAddMarkerSheet,
                    capturedMarkerTime: $capturedMarkerTime,
                    playbackSpeed: $playbackSpeed,
                    viewModel: viewModel,
                    onSeek: { seconds in seekTo(seconds) },
                    onTitleUpdated: { newTitle, newDetails in
                        applyLocalSceneEdit(Scene(id: activeScene.id, title: newTitle, details: newDetails, director: activeScene.director, date: activeScene.date, duration: activeScene.duration, studio: activeScene.studio, performers: activeScene.performers, files: activeScene.files, tags: activeScene.tags, galleries: activeScene.galleries, groups: activeScene.groups, organized: activeScene.organized, resumeTime: activeScene.resumeTime, playCount: activeScene.playCount, oCounter: activeScene.oCounter, rating100: activeScene.rating100, createdAt: activeScene.createdAt, updatedAt: activeScene.updatedAt, paths: activeScene.paths, sceneMarkers: activeScene.sceneMarkers, interactive: activeScene.interactive, stashIds: activeScene.stashIds, captions: activeScene.captions, customFields: activeScene.customFields))
                    },
                    onMarkFinished: { markAsFinished() }
                )
            }
            .background(Color.secondaryAppBackground)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
            .cardShadow()

        case .heatmap:
            SceneHeatmapCard(
                heatmapURL: activeScene.heatmapURL,
                funscriptURL: activeScene.funscriptURL,
                durationSeconds: activeScene.sceneDuration ?? 0,
                position: playhead,
                onSeek: { seconds in seekTo(seconds) },
                onSeekCommit: { seconds in commitScrub(to: seconds) },
                onScrubStateChange: { active in
                    isScrubbing = active
                    if active {
                        playbackActivityTracker.stop()
                    }
                }
            )

        case .aiMotion:
            StashSyncCard()

        case .similarScenes:
            // stashy+ — hides itself when Suggestions is off or nothing is similar.
            SceneSimilarScenesCard(scenes: similarScenes, isLoading: isLoadingSimilarScenes)

        case .performersStudio:
            // Metadata: studio, performers (+ director), galleries — horizontal scroll.
            performersStudioCard

        case .groups:
            SceneGroupsCard(
                sceneId: activeScene.id,
                groups: activeScene.groups ?? [],
                onGroupsUpdated: { updated in
                    applyLocalSceneEdit(Scene(id: activeScene.id, title: activeScene.title, details: activeScene.details, director: activeScene.director, date: activeScene.date, duration: activeScene.duration, studio: activeScene.studio, performers: activeScene.performers, files: activeScene.files, tags: activeScene.tags, galleries: activeScene.galleries, groups: updated, organized: activeScene.organized, resumeTime: activeScene.resumeTime, playCount: activeScene.playCount, oCounter: activeScene.oCounter, rating100: activeScene.rating100, createdAt: activeScene.createdAt, updatedAt: activeScene.updatedAt, paths: activeScene.paths, sceneMarkers: activeScene.sceneMarkers, interactive: activeScene.interactive, stashIds: activeScene.stashIds, captions: activeScene.captions, customFields: activeScene.customFields))
                },
                viewModel: viewModel
            )

        case .tags:
            SceneTagsCard(
                sceneId: activeScene.id,
                tags: activeScene.tags,
                onTagsUpdated: { updated in
                    applyLocalSceneEdit(Scene(id: activeScene.id, title: activeScene.title, details: activeScene.details, director: activeScene.director, date: activeScene.date, duration: activeScene.duration, studio: activeScene.studio, performers: activeScene.performers, files: activeScene.files, tags: updated, galleries: activeScene.galleries, groups: activeScene.groups, organized: activeScene.organized, resumeTime: activeScene.resumeTime, playCount: activeScene.playCount, oCounter: activeScene.oCounter, rating100: activeScene.rating100, createdAt: activeScene.createdAt, updatedAt: activeScene.updatedAt, paths: activeScene.paths, sceneMarkers: activeScene.sceneMarkers, interactive: activeScene.interactive, stashIds: activeScene.stashIds, captions: activeScene.captions, customFields: activeScene.customFields))
                },
                countContext: .scenes,
                viewModel: viewModel,
                isTagsExpanded: $isTagsExpanded,
                tagsTotalHeight: $tagsTotalHeight
            )

        }
    }

    private var showsPerformersStudioCard: Bool {
        ScenePerformersStudioCard.isVisible(
            performers: activeScene.performers,
            studio: activeScene.studio,
            director: activeScene.normalizedDirector,
            galleries: activeScene.galleries,
            editing: appearanceManager.isEditModeEnabled
        )
    }

    /// Metadata: studio, performers (+ director), galleries — writes through `sceneUpdate`.
    private var performersStudioCard: some View {
        ScenePerformersStudioCard(
            sceneId: activeScene.id,
            sceneDate: activeScene.date,
            performers: activeScene.performers,
            studio: activeScene.studio,
            director: activeScene.normalizedDirector,
            onPerformersUpdated: { updated in
                applyLocalSceneEdit(Scene(id: activeScene.id, title: activeScene.title, details: activeScene.details, director: activeScene.director, date: activeScene.date, duration: activeScene.duration, studio: activeScene.studio, performers: updated, files: activeScene.files, tags: activeScene.tags, galleries: activeScene.galleries, groups: activeScene.groups, organized: activeScene.organized, resumeTime: activeScene.resumeTime, playCount: activeScene.playCount, oCounter: activeScene.oCounter, rating100: activeScene.rating100, createdAt: activeScene.createdAt, updatedAt: activeScene.updatedAt, paths: activeScene.paths, sceneMarkers: activeScene.sceneMarkers, interactive: activeScene.interactive, stashIds: activeScene.stashIds, captions: activeScene.captions, customFields: activeScene.customFields))
            },
            onStudioUpdated: { updated in
                applyLocalSceneEdit(Scene(id: activeScene.id, title: activeScene.title, details: activeScene.details, director: activeScene.director, date: activeScene.date, duration: activeScene.duration, studio: updated, performers: activeScene.performers, files: activeScene.files, tags: activeScene.tags, galleries: activeScene.galleries, groups: activeScene.groups, organized: activeScene.organized, resumeTime: activeScene.resumeTime, playCount: activeScene.playCount, oCounter: activeScene.oCounter, rating100: activeScene.rating100, createdAt: activeScene.createdAt, updatedAt: activeScene.updatedAt, paths: activeScene.paths, sceneMarkers: activeScene.sceneMarkers, interactive: activeScene.interactive, stashIds: activeScene.stashIds, captions: activeScene.captions, customFields: activeScene.customFields))
            },
            galleries: activeScene.galleries ?? [],
            onGalleriesUpdated: { updated in
                applyLocalSceneEdit(Scene(id: activeScene.id, title: activeScene.title, details: activeScene.details, director: activeScene.director, date: activeScene.date, duration: activeScene.duration, studio: activeScene.studio, performers: activeScene.performers, files: activeScene.files, tags: activeScene.tags, galleries: updated, groups: activeScene.groups, organized: activeScene.organized, resumeTime: activeScene.resumeTime, playCount: activeScene.playCount, oCounter: activeScene.oCounter, rating100: activeScene.rating100, createdAt: activeScene.createdAt, updatedAt: activeScene.updatedAt, paths: activeScene.paths, sceneMarkers: activeScene.sceneMarkers, interactive: activeScene.interactive, stashIds: activeScene.stashIds, captions: activeScene.captions, customFields: activeScene.customFields))
            },
            viewModel: viewModel
        )
    }

    /// Updates local Scene Detail state and notifies catalog lists (title, studio, tags, …).
    private func applyLocalSceneEdit(_ updated: Scene) {
        // The copies built here leave the studio code out; keep the one the page has.
        let updated = updated.code == nil ? updated.withCode(activeScene.code) : updated
        activeScene = updated
        updated.postListMetadataUpdated()
    }

    /// Experiment: Play always plays on this page, also with the mini player on; the video moves
    /// to the bar only when the page is left (`finishDisappearTeardown`). `true` here sends Play
    /// to Now Playing instead, as before:
    /// `!playerOnly && !presentedFromMiniPlayer && MiniPlayerStore.shared.isEnabled` (never on tvOS).
    private var playsInNowPlaying: Bool { false }

    /// "Mark as Finished": drops the resume point. The cover goes back to its plain play
    /// button and the lists lose the progress bar; no play is added.
    private func markAsFinished() {
        let sceneId = activeScene.id
        let previous = activeScene.resumeTime
        HapticManager.light()
        withAnimation(DesignTokens.Animation.quick) { activeScene = activeScene.withResumeTime(0) }
        viewModel.markSceneFinished(sceneId: sceneId, previousResumeTime: previous) { saved in
            if !saved, activeScene.id == sceneId, let previous {
                activeScene = activeScene.withResumeTime(previous)
            }
        }
    }

    private func startPlayback(resume: Bool, startAt: Double? = nil, forcedStart: Double? = nil) {
        #if !os(tvOS)
        if playsInNowPlaying {
            MiniPlayerStore.shared.openNowPlaying(activeScene, startAt: forcedStart ?? startAt ?? (resume ? nil : 0))
            return
        }
        // Plays on this page (Now Playing's Details, its embedded player): listed right away,
        // not only once the page hands the video to the bar.
        if MiniPlayerStore.shared.isEnabled { MiniPlayerStore.shared.notePlaying(activeScene) }
        #endif
        guard let url = activeScene.aetherVideoURL else { return }

        // The mini player still runs this scene: take its engine back instead of reloading.
        let adoptedFromMiniPlayer = takeEngineFromMiniPlayer()
        // An explicit start wins over the resume point and the adopted engine's position:
        // an external link's (`forcedStart`), then a tapped marker's / seek's (`startAt`).
        // It goes into the load itself; a seek queued behind a load that has not started yet
        // was lost, and the scene started at the top instead of at the marker.
        let explicitStart = forcedStart ?? startAt
        let resumeTarget: Double? = {
            if let explicitStart { return max(0, explicitStart) }
            guard resume, !adoptedFromMiniPlayer, let time = activeScene.resumeTime, time > 0 else { return nil }
            return time
        }()
        // …and plays, even when the mini player held it paused.
        if explicitStart != nil { adoptedPaused = false }

        if aetherEngine == nil {
            let engine: AetherSceneEngine
            do {
                engine = try AetherSceneEngine()
            } catch {
                AppLog.error("Playback engine unavailable: \(error.localizedDescription)")
                ToastManager.shared.show(
                    tr("playback_engine_unavailable"),
                    icon: "exclamationmark.triangle",
                    style: .error
                )
                return
            }

            AppLog.debug("🎬 Player initializing with URL: \(redactedURLString(url))")
            isMuted = ScenePlayerMute.initialValue()
            engine.isMuted = isMuted
            engine.rate = Float(playbackSpeed)

            wireEngineCallbacks(engine)

            aetherEngine = engine
            let scene = activeScene
            Task {
                await engine.load(url: url, startAt: (resumeTarget ?? 0) > 0 ? resumeTarget : nil, autoplay: true)
                registerAetherCaptions(on: engine, scene: scene)
            }
        } else if let resumeTarget, let engine = aetherEngine {
            Task { await engine.seek(to: resumeTarget) }
        }

        // The mini player's full view shows the running video straight away: no cover fade.
        if playerOnly {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) { isPlaybackStarted = true }
        } else {
            withAnimation {
                isPlaybackStarted = true
            }
        }
        // Live captions (AI Subs) share the caption channel with server VTT; the controller is
        // driven by the engine clock.
        if let engine = aetherEngine {
            subtitleController.attach(aether: engine)
        }
        // A paused mini player stays paused when its full view takes the engine back.
        if adoptedPaused {
            adoptedPaused = false
        } else {
            aetherEngine?.play()
        }

        // A fresh engine still reads 0 here: where it is about to start is the start target.
        let position = resumeTarget ?? aetherEngine?.currentTime ?? 0
        if handyManager.isSyncing {
            handyManager.play(at: position)
        }
        if buttplugManager.isConnected {
            buttplugManager.play(at: position)
        }
        if loveSpouseManager.isSyncing {
            loveSpouseManager.play(at: position)
        }
        ensurePlaybackActivityConfigured()
        playbackActivityTracker.start()

        // Above 0 the play is credited from the playhead callbacks once the threshold is passed.
        if !hasAddedPlay, playCountThreshold <= 0 {
            registerScenePlay()
        }
    }

    /// Settings › Playback › "Count as played — Player": seconds of playback before the scene
    /// gets its play count. Measured as time actually watched on this page (`playCountClock`),
    /// never on the playhead: a resumed scene, or one skipped ahead, needs that many seconds of
    /// real playback too.
    private var playCountThreshold: Double {
        max(0, TabManager.shared.playCountPlayerSeconds)
    }

    private func creditPlayIfWatchedEnough() {
        guard !hasAddedPlay, playCountClock.watchedSeconds >= playCountThreshold else { return }
        registerScenePlay()
    }

    /// Stash's server captions as selectable external subtitle tracks on the engine. Registering
    /// them republishes `subtitleTracks`, so "Show subtitles automatically" (Settings → Playback)
    /// can pick one; otherwise the user picks from the Audio & Subtitles menu.
    /// Takes the engine back from the mini player when it plays this scene; any other scene
    /// the mini player runs is closed, since this page is about to start its own.
    private func takeEngineFromMiniPlayer() -> Bool {
        #if !os(tvOS)
        guard aetherEngine == nil else { return false }
        if let handedBack = MiniPlayerStore.shared.take(sceneId: activeScene.id) {
            let engine = handedBack.engine
            if handedBack.playRegistered { hasAddedPlay = true }
            adoptedPaused = !engine.isPlaying
            wireEngineCallbacks(engine)
            aetherEngine = engine
            // The bar may have been toggled meanwhile; the page's mute button follows the engine.
            isMuted = engine.isMuted
            return true
        }
        MiniPlayerStore.shared.yield(to: activeScene.id)
        #endif
        return false
    }

    private var miniPlayerShowsThisScene: Bool {
        #if !os(tvOS)
        MiniPlayerStore.shared.session?.scene.id == activeScene.id
        #else
        false
        #endif
    }

    /// Page-side engine callbacks. Set on a fresh engine and again on one the mini player
    /// hands back, since the mini player replaces them while it owns the engine.
    private func wireEngineCallbacks(_ engine: AetherSceneEngine) {
        engine.onTime = { [weak engine] seconds, duration in
            if seconds >= 0 {
                playhead.seconds = seconds
                let total = duration > 0 ? duration : (activeScene.sceneDuration ?? 0)
                playbackActivityTracker.setPosition(currentTime: seconds, duration: total)
                if engine?.isPlaying == true {
                    ensurePlaybackActivityConfigured()
                    playbackActivityTracker.start()
                }
            }
            playCountClock.sample(playhead: seconds,
                                  isPlaying: engine?.isPlaying == true && !isScrubbing)
            creditPlayIfWatchedEnough()
        }
        // In the mini player's full view the watchlist plays on.
        engine.onReachedEnd = playerOnly ? { MiniPlayerStore.shared.advanceNowPlaying() } : nil
        engine.onPlayingChanged = { [weak engine] playing in
            guard let engine else { return }
            handleAetherPlayingChange(engine, playing: playing)
        }
        // A (re)load swaps the analysis item in place — re-attach AI Motion to the new one.
        engine.onAnalysisItemChanged = { _ in
            ensureAetherVideoAnalysis()
        }

        // Server transcodes the engine falls back to when the original will not play.
        engine.fallbackSources = activeScene.transcodeFallbackURLs
        engine.fallbackDeclaredDuration = activeScene.sceneDuration
        engine.onTranscodeFallback = { _ in
            guard !didAnnounceTranscodeFallback else { return }
            didAnnounceTranscodeFallback = true
            ToastManager.shared.show(
                tr("hint_original_could_not_be_played"),
                icon: "arrow.triangle.2.circlepath",
                style: .error
            )
        }
    }

    private func registerAetherCaptions(on engine: AetherSceneEngine, scene: Scene) {
        guard let captions = scene.captions, !captions.isEmpty else { return }
        for caption in captions {
            guard let url = SubtitleController.captionURL(for: caption, scene: scene) else { continue }
            let language = caption.languageCode.isEmpty || caption.languageCode == "00"
                ? nil
                : caption.languageCode
            let name = language.flatMap { Locale.current.localizedString(forIdentifier: $0) }
                ?? language?.uppercased()
                ?? tr("captions")
            engine.addExternalSubtitleTrack(url: url,
                                            name: name,
                                            language: language,
                                            formatHint: caption.captionType)
        }
    }

    /// Play-state fan-out: activity tracker, StashSync and the device managers.
    private func handleAetherPlayingChange(_ aether: AetherSceneEngine, playing: Bool) {
        // Scrubbing produces rapid playing/paused transitions; `commitScrub` handles the resume.
        if isScrubbing { return }
        let currentTime = aether.currentTime
        let duration = aether.duration > 0 ? aether.duration : (activeScene.sceneDuration ?? 0)
        playbackActivityTracker.setPosition(currentTime: currentTime, duration: duration)
        ensurePlaybackActivityConfigured()

        if !playing {
            playbackActivityTracker.stop()
            StashSyncManager.shared.stop()
            if handyManager.isSyncing || handyManager.isStashSyncMode { handyManager.pause() }
            if buttplugManager.isSyncing || buttplugManager.isStashSyncMode { buttplugManager.pause() }
            if loveSpouseManager.isSyncing || loveSpouseManager.isStashSyncMode { loveSpouseManager.pause() }
        } else {
            playbackActivityTracker.start()
            ensureAetherVideoAnalysis()
            let stashSyncActive = handyManager.isStashSyncMode || buttplugManager.isStashSyncMode || loveSpouseManager.isStashSyncMode
            if stashSyncActive { StashSyncManager.shared.start() }
            if handyManager.isSyncing || handyManager.isStashSyncMode { handyManager.play(at: currentTime) }
            if buttplugManager.isSyncing || buttplugManager.isStashSyncMode { buttplugManager.play(at: currentTime) }
            if loveSpouseManager.isSyncing || loveSpouseManager.isStashSyncMode { loveSpouseManager.play(at: currentTime) }
        }
    }

    /// One in-flight engine seek at a time; the latest scrub target wins.
    private func enqueueAetherSeek(_ aether: AetherSceneEngine, to seconds: Double) {
        // A seek is not watch time: restart the "Count as played" interval at the new spot.
        playCountClock.breakInterval()
        pendingAetherSeek = seconds
        guard !aetherSeekInFlight else { return }
        aetherSeekInFlight = true
        Task { @MainActor in
            while let target = pendingAetherSeek {
                pendingAetherSeek = nil
                await aether.seek(to: target)
            }
            aetherSeekInFlight = false
        }
    }

    private func registerScenePlay() {
        viewModel.addScenePlay(sceneId: activeScene.id)
        hasAddedPlay = true
        NotificationCenter.default.post(
            name: NSNotification.Name("ScenePlayAdded"),
            object: nil,
            userInfo: ["sceneId": activeScene.id]
        )
    }

    private func deleteSceneWithFiles() {
        isDeleting = true
        viewModel.deleteSceneWithFiles(scene: activeScene) { success in
            if success {
                AppLog.debug("🎉 Scene and files completely removed!")
                ToastManager.shared.show(tr("scene_deleted"), icon: "trash", style: .success)
                self.dismiss()
            } else {
                isDeleting = false
                ToastManager.shared.show(tr("error_delete_scene"), icon: "exclamationmark.triangle", style: .error)
                AppLog.error("❌ Failed to delete scene or files")
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let h = Int(seconds) / 3600
        let m = (Int(seconds) % 3600) / 60
        let s = Int(seconds) % 60
        
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        } else {
            return String(format: "%d:%02d", m, s)
        }
    }

    private func stopPreview() {
        withAnimation(.easeOut(duration: 0.2)) {
            isPreviewing = false
        }
    }

    private func seekTo(_ seconds: Double) {
        if !isPlaybackStarted {
            // Nothing loaded yet (a marker tapped on the cover): the load itself starts there,
            // instead of loading from the top and seeking after it. Later taps while it is
            // still loading take the path below; the engine keeps the newest one as the start.
            pendingStart.item?.cancel()
            pendingStart.item = nil
            startPlayback(resume: false, startAt: seconds)
            if !playsInNowPlaying, isPlaybackStarted {
                playbackActivityTracker.noteSeek(to: seconds)
            }
            return
        }

        guard let aether = aetherEngine else { return }
        enqueueAetherSeek(aether, to: seconds)
        playbackActivityTracker.noteSeek(to: seconds)
        // While actively scrubbing we don't kick device-syncs on every micro-seek (that
        // explodes network / Bluetooth traffic). Final commit happens on drag end via
        // `commitScrub(to:)`.
        guard !isScrubbing else { return }
        aether.play()
        if handyManager.isSyncing {
            handyManager.play(at: seconds)
        }
        if buttplugManager.isConnected {
            buttplugManager.play(at: seconds)
        }
        if loveSpouseManager.isSyncing {
            loveSpouseManager.play(at: seconds)
        }
    }

    /// Called from the heatmap scrubber when the user releases the drag.
    /// Does the final accurate seek + sync resume.
    private func commitScrub(to seconds: Double) {
        guard let aether = aetherEngine else { return }
        enqueueAetherSeek(aether, to: seconds)
        playbackActivityTracker.noteSeek(to: seconds)
        aether.play()
        if handyManager.isSyncing { handyManager.play(at: seconds) }
        if buttplugManager.isConnected { buttplugManager.play(at: seconds) }
        if loveSpouseManager.isSyncing { loveSpouseManager.play(at: seconds) }
    }

    private func infoPill(icon: String, text: String, color: Color? = nil) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.caption)
                .foregroundColor(color ?? Color.pillAccent)
            Text(text)
                .font(.caption)
                .fontWeight(.bold)
                .foregroundColor(.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            ZStack {
                Color.appBackground
                (color ?? appearanceManager.tintColor).opacity(0.15)
            }
        )
        .clipShape(Capsule())
        .overlay(Capsule().stroke((color ?? appearanceManager.tintColor).opacity(0.4), lineWidth: 0.5))
    }
    
}

// Extensions for Scene conversion

// Extension to convert ScenePerformer to Performer for navigation
extension ScenePerformer {
    func toPerformer() -> Performer {
        return Performer(
            id: self.id,
            name: self.name,
            disambiguation: nil,
            birthdate: self.birthdate,
            country: nil,
            imagePath: nil,
            // Scene queries leave the counts out. The performer is in this scene, so there is at
            // least one: their page opens on Scenes and loads the real count itself.
            sceneCount: self.sceneCount ?? 1,
            galleryCount: self.galleryCount ?? 0,
            gender: nil,
            ethnicity: nil,
            height: nil,
            weight: nil,
            measurements: nil,
            fakeTits: nil,
            penis_length: nil,
            careerLength: nil,
            tattoos: nil,
            piercings: nil,
            aliasList: nil,
            favorite: nil,
            rating100: nil,
            createdAt: nil,
            updatedAt: nil,
            oCounter: nil
        )
    }
}

// Extension to convert SceneStudio to Studio for navigation
extension SceneStudio {
    func toStudio() -> Studio {
        return Studio(
            id: self.id,
            name: self.name,
            url: nil,
            sceneCount: 0,
            performerCount: nil,
            galleryCount: nil,
            details: nil,
            imagePath: nil,
            favorite: nil,
            rating100: nil,
            createdAt: nil,
            updatedAt: nil
        )
    }
}

/// The picture of a marker being created, captured while its sheet is open.
@MainActor
final class MarkerStartStill {
    let task: Task<Data?, Never>
    private var finished = false

    init(_ capture: @escaping @MainActor () async -> Data?) {
        task = Task { await capture() }
        Task {
            _ = await task.value
            finished = true
        }
    }

    /// The frame, or nil when there is none or it takes longer than `seconds`: a slow server
    /// must not hold up the marker.
    func jpeg(within seconds: Double) async -> Data? {
        let deadline = Date().addingTimeInterval(seconds)
        while !finished {
            guard Date() < deadline else { return nil }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return await task.value
    }
}

struct AddMarkerSheet: View {
    let sceneId: String
    let sceneTitle: String
    let sceneTagIds: Set<String>
    let seconds: Double
    /// What Custom plays, and the source of the marker still when there is no engine.
    let videoSource: MarkerVideoSource
    /// Captures the still at the marker start (same path as Scene Cover) from the file it
    /// already has open. nil in Feeds and before playback has started.
    let aetherEngine: AetherSceneEngine?
    @ObservedObject var viewModel: StashDBViewModel
    /// Gets the start the marker was created with.
    var onComplete: (Double) -> Void
    @Environment(\.stashyDismiss) var dismiss
    @ObservedObject var appearanceManager = AppearanceManager.shared
    
    @State private var primaryTagId: String = ""
    @State private var tags: [Tag] = []
    @State private var searchText: String = ""
    @State private var isCreating = false
    /// Taken as soon as the sheet opens, so it is ready by the time the tag is picked.
    @State private var startStill: MarkerStartStill?
    @State private var isLoadingTags = false
    @State private var endTimeString: String = ""
    /// Quick pick for the end time, in seconds after the start. nil once the field is typed in.
    @State private var quickDuration: Int?
    /// The cutting tool, while Custom is on. Not observed here: it changes with every frame, and
    /// only the views showing times and picture have to follow.
    @State private var trim: MarkerTrimModel?
    @FocusState private var isTagSearchFocused: Bool
    @FocusState private var isEndTimeFocused: Bool
    /// The sheet is too short for the time card, the search field and its results in one
    /// column (an iPhone in landscape, the iPhone Duo's outer display turned): about 390 pt
    /// minus the keyboard and the top bar leaves ~120 pt, not even one result row below the
    /// field. Then the results get a column of their own beside the field, from the top bar
    /// down to the keyboard. Measured from the sheet's own height without the keyboard, never
    /// from the screen or the orientation; the layout never changes with the focus, so a row
    /// tap can't land on a row that moved.
    @State private var isCompactHeight = false

    static let compactHeightLimit: CGFloat = 500

    private func pickTag(_ tag: Tag) {
        // The tag is the marker's name, so a second tap simply renames it by picking another tag.
        primaryTagId = tag.id
        // On a short sheet the keyboard hides most of the sheet: a pick ends the search.
        if isCompactHeight { isTagSearchFocused = false }
    }

    /// The marker is named after its primary tag — there is no separate name field.
    private var title: String {
        tags.first(where: { $0.id == primaryTagId })?.name ?? ""
    }
    
    var filteredTags: [Tag] {
        let base: [Tag]
        if searchText.isEmpty {
            base = tags
        } else {
            base = tags.filter { $0.name.lowercased().contains(searchText.lowercased()) }
        }
        var sceneTags: [Tag] = []
        var otherTags: [Tag] = []
        for tag in base {
            if sceneTagIds.contains(tag.id) {
                sceneTags.append(tag)
            } else {
                otherTags.append(tag)
            }
        }
        return sceneTags + otherTags
    }
    
    private var canAddMarker: Bool {
        !primaryTagId.isEmpty && !title.isEmpty && !isCreating
    }

    var body: some View {
        NavigationStack {
            Group {
                if isCompactHeight {
                    // An inset-grouped Form takes its side margin from the safe area / screen
                    // edge it touches; the two inner edges touch neither and get none, so with
                    // no spacing the cards of both columns met in the middle. The gap is the
                    // same 20 pt the cards keep to the safe area on the outer sides.
                    HStack(alignment: .top, spacing: DesignTokens.Spacing.lg) {
                        Form {
                            Section(header: Text(tr("primary_tag"))) {
                                tagSearchField
                                if let picked = tags.first(where: { $0.id == primaryTagId }) {
                                    Label(picked.name, systemImage: "checkmark")
                                        .foregroundColor(appearanceManager.tintColor)
                                }
                            }
                            .listRowBackground(Color.secondaryAppBackground)

                            markerDetailsSection
                        }
                        .frame(maxWidth: .infinity)

                        // Results only: they start right below the top bar, so two or three rows
                        // stay above the keyboard.
                        // With Custom on, the cutting tool takes this column until the search
                        // field is tapped; it stays mounted, so the picture keeps its player.
                        ZStack {
                            if trim == nil || isTagSearchFocused {
                                Form {
                                    Section {
                                        tagResults
                                    }
                                    .listRowBackground(Color.secondaryAppBackground)
                                }
                                .contentMargins(.top, 8, for: .scrollContent)
                                .scrollDismissesKeyboard(.interactively)
                            }
                            if let trim {
                                Form {
                                    Section {
                                        MarkerTrimStudio(model: trim, isCompact: true)
                                    }
                                    .listRowBackground(Color.secondaryAppBackground)
                                }
                                .contentMargins(.top, 8, for: .scrollContent)
                                .opacity(isTagSearchFocused ? 0 : 1)
                                .allowsHitTesting(!isTagSearchFocused)
                                .accessibilityHidden(isTagSearchFocused)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else {
                    Form {
                        markerDetailsSection

                        Section(header: Text(tr("primary_tag"))) {
                            tagSearchField
                            tagResults
                        }
                        .listRowBackground(Color.secondaryAppBackground)
                    }
                }
            }
            .applyAppBackground()
            .scrollContentBackground(.hidden)
            // The app-wide Done bar (44 pt) would cover the top result row on a short sheet;
            // both fields here have their own Done / Return key.
            .suppressesKeyboardDoneBar(isCompactHeight)
            .stashyModalSheetChrome(tr("action_add_marker"), onBack: { dismiss() }) {
                StashyChromeTrailingTextButton(
                    title: tr("action_add"),
                    enabled: canAddMarker,
                    isBusy: isCreating
                ) {
                    createMarker()
                }
            }
            .background {
                // The sheet's height without the keyboard: one Bool, so a keyboard or resize
                // animation does not rebuild the sheet every frame.
                GeometryReader { geometry in
                    let isCompact = geometry.size.height < Self.compactHeightLimit
                    Color.clear
                        .onAppear { isCompactHeight = isCompact }
                        .onChange(of: isCompact) { _, newValue in isCompactHeight = newValue }
                }
                .ignoresSafeArea(.keyboard)
            }
            // A handle dragged downwards must not close the sheet.
            .interactiveDismissDisabled(trim != nil)
            .onChange(of: isTagSearchFocused) { _, isFocused in
                if isFocused { trim?.pause() }
            }
            .onDisappear { trim?.close() }
            .onAppear {
                if startStill == nil { startStill = captureStartStill() }
                isLoadingTags = true
                // The primary tag names a marker: the tags used on markers most come first.
                viewModel.fetchAllTags(for: .markers) { fetchedTags in
                    DispatchQueue.main.async {
                        self.tags = fetchedTags
                        self.isLoadingTags = false
                    }
                }
            }
        }
    }

    private var markerDetailsSection: some View {
        Section(header: Text(tr("marker_details"))) {
            if let trim {
                MarkerTrimTimeRow(model: trim, handle: .start)
                MarkerTrimTimeRow(model: trim, handle: .end)
            } else {
                plainTimeRows
            }

            // Quick picks: end the marker 30 / 60 / 90 s after its start. Custom opens the
            // cutting tool for both.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    quickLengthButtons
                    customLengthButton(keepsWidth: true)
                }
                VStack(spacing: 8) {
                    HStack(spacing: 8) { quickLengthButtons }
                    customLengthButton(keepsWidth: false)
                }
            }

            if let trim, !isCompactHeight {
                MarkerTrimStudio(model: trim)
            }
        }
        .listRowBackground(Color.secondaryAppBackground)
    }

    private var quickLengthButtons: some View {
        ForEach([30, 60, 90], id: \.self) { duration in
            let isSelected = trim == nil && quickDuration == duration
            lengthButton("+\(duration)s", isSelected: isSelected) {
                closeTrim()
                quickDuration = isSelected ? nil : duration
                endTimeString = isSelected ? "" : quickEndString(duration)
            }
        }
    }

    private func customLengthButton(keepsWidth: Bool) -> some View {
        lengthButton(tr("custom"), isSelected: trim != nil, keepsWidth: keepsWidth) {
            if trim == nil { openTrim() } else { closeTrim() }
        }
    }

    /// `keepsWidth`: a word takes the room it needs ("Benutzerdefiniert"), the numbers share the rest.
    private func lengthButton(_ title: String, isSelected: Bool, keepsWidth: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .foregroundColor(isSelected ? Color.onAppTint : .primary)
                .padding(.horizontal, keepsWidth ? 14 : 0)
                .frame(minWidth: 44, maxWidth: keepsWidth ? nil : .infinity)
                .padding(.vertical, 8)
                .background(isSelected ? appearanceManager.tintColor : Color.appBackground)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .layoutPriority(keepsWidth ? 1 : 0)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Custom: an end already chosen is taken over, else the tool presets one.
    private func openTrim() {
        isTagSearchFocused = false
        trim = MarkerTrimModel(source: videoSource, start: seconds, end: parseTime(endTimeString), hostEngine: aetherEngine)
        quickDuration = nil
        endTimeString = ""
    }

    private func closeTrim() {
        trim?.close()
        trim = nil
    }

    /// Start and end without Custom: the start is fixed, the end is optional. Times look the
    /// same as in `MarkerTrimTimeRow`, so nothing changes its format when Custom is tapped.
    @ViewBuilder
    private var plainTimeRows: some View {
        HStack {
            Text(MarkerTrimTimeRow.title("action_start_time"))
            Spacer()
            Text(MarkerTrimModel.timeText(seconds))
                .monospacedDigit()
                .foregroundColor(.secondary)
        }

        HStack {
            Text(MarkerTrimTimeRow.title("end_time_optional"))
            Spacer()
            // No keyboard toolbar here: the SwiftUI `.keyboard` toolbar inside a
            // sheet over the fullscreen cover froze the app in landscape (layout
            // loop). The numbers-and-punctuation keyboard has its own Return key.
            TextField(tr("seconds_or_mm_ss"), text: $endTimeString)
                .focused($isEndTimeFocused)
                .monospacedDigit()
                .foregroundColor(.secondary)
                .multilineTextAlignment(.trailing)
                .keyboardType(.numbersAndPunctuation)
                .submitLabel(.done)
                .onChange(of: endTimeString) { _, newValue in
                    // Typing replaces a quick pick; the pick itself writes the
                    // same string, so only a different value clears it.
                    if let quickDuration, newValue != quickEndString(quickDuration) {
                        self.quickDuration = nil
                    }
                }
                .onChange(of: isEndTimeFocused) { _, isFocused in
                    // "95" or "1:35" turns into the format of the start once typing is over.
                    guard !isFocused, let end = parseTime(endTimeString) else { return }
                    endTimeString = MarkerTrimModel.timeText(end)
                }
        }
    }

    private var tagSearchField: some View {
        TextField(tr("placeholder_search_tags"), text: $searchText)
            .focused($isTagSearchFocused)
            .submitLabel(.done)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
    }

    @ViewBuilder
    private var tagResults: some View {
        if isLoadingTags {
            HStack {
                Spacer()
                ProgressView(tr("loading_tags"))
                Spacer()
            }
            .padding()
        } else if tags.isEmpty {
            Text(tr("empty_tags_found_on_server"))
                .foregroundColor(.secondary)
                .padding()
        } else {
            ForEach(filteredTags.prefix(20), id: \.id) { tag in
                // A Button, not onTapGesture: inside a Form it gets the row's own
                // tap handling and fires on touch-up even while the keyboard is up.
                Button {
                    pickTag(tag)
                } label: {
                    HStack {
                        Text(tag.name)
                            .foregroundColor(.primary)
                        Spacer()
                        if let label = TagCountContext.markers.label(for: tag) {
                            Text(label)
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        if primaryTagId == tag.id {
                            Image(systemName: "checkmark")
                                .foregroundColor(appearanceManager.tintColor)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if filteredTags.count > 20 {
                Text(tr("type_more_to_refine_search_menu"))
                    .font(.caption)
                    .foregroundColor(.secondary)
            } else if !searchText.isEmpty && filteredTags.isEmpty {
                Text(tr("empty_tags_match_arg", searchText))
                    .foregroundColor(.secondary)
            }
        }
    }

    
    private func createMarker() {
        isCreating = true
        trim?.pause()
        let startSeconds = trim?.range.start ?? seconds
        let endSeconds = trim?.range.end ?? parseTime(endTimeString)
        let still = trim?.startStill() ?? startStill ?? captureStartStill()

        viewModel.createSceneMarker(
            sceneId: sceneId,
            title: title,
            seconds: startSeconds,
            endSeconds: endSeconds,
            primaryTagId: primaryTagId
        ) { success, createdMarker in
            Task { @MainActor in
                guard success, let createdMarker else {
                    self.isCreating = false
                    return
                }

                // In the cache before anything loads the marker's picture: until the server
                // has generated its own, it only answers with a "Pending" placeholder. The
                // frame was taken when the sheet opened, so there is hardly ever a wait.
                let frame = await still.jpeg(within: 4)
                if let frame {
                    ImageCache.shared.storeMarkerStill(frame, marker: createdMarker, sceneId: sceneId)
                }
                self.isCreating = false

                NotificationCenter.default.post(
                    name: NSNotification.Name("SceneMarkerCreated"),
                    object: nil,
                    userInfo: [
                        "sceneId": sceneId,
                        "markerId": createdMarker.id,
                        "title": createdMarker.title ?? title,
                        "sceneTitle": sceneTitle,
                        "thumbnailPath": createdMarker.screenshot as Any
                    ]
                )

                // Dismiss first: `onComplete` refetches the scene and rebuilds the host,
                // which could leave the sheet standing when the environment dismiss
                // came second.
                self.dismiss()
                self.onComplete(startSeconds)
                Self.generateServerFiles(for: createdMarker, sceneId: sceneId, viewModel: viewModel)

                if frame == nil, let late = await still.task.value {
                    ImageCache.shared.storeMarkerStill(late, marker: createdMarker, sceneId: sceneId)
                    Self.postScreenshotReady(createdMarker)
                }
            }
        }
    }

    /// The frame at the marker's start: from the engine that has the file open, else (Feeds)
    /// read from the video itself.
    private func captureStartStill() -> MarkerStartStill {
        let engine = aetherEngine, url = videoSource.url, start = max(0, seconds)
        return MarkerStartStill {
            guard let url else { return nil }
            let image: UIImage?
            if let engine {
                image = await engine.captureFrame(at: start, maxSize: kCaptureFrameMaxSize)
            } else {
                image = await AetherSceneEngine.captureFrame(from: url, at: start, maxSize: kCaptureFrameMaxSize)
            }
            return image?.jpegData(compressionQuality: 0.88)
        }
    }

    /// Persist on the server: Stash has no marker image upload field (unlike scene
    /// `cover_image`), so generate the still at start time. Must scope by sceneIDs so Stash
    /// creates `generated/markers/<hash>/`.
    static func generateServerFiles(for marker: SceneMarker, sceneId: String, viewModel: StashDBViewModel,
                                    replacing: MarkerPictureOrigin? = nil) {
        viewModel.generateMarkerScreenshots(sceneId: sceneId) { started, jobId in
            // Video + animated preview for the new marker (Feeds, marker cards). Separate job:
            // it must not use the screenshot job's `overwrite`, which would re-render every
            // marker of the scene. Queued second, it takes far longer than the still.
            viewModel.generateMarkerPreviews(sceneId: sceneId)

            guard started else {
                AppLog.error("⚠️ Marker screenshot generate failed to start for scene \(sceneId)")
                return
            }
            guard let jobId, !jobId.isEmpty else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { Self.postScreenshotReady(marker, replacing: replacing) }
                return
            }
            viewModel.waitForJob(id: jobId, timeout: 120) { jobSuccess, message in
                guard jobSuccess else {
                    AppLog.error("⚠️ Marker screenshot generate job failed: \(message)")
                    return
                }
                DispatchQueue.main.async { Self.postScreenshotReady(marker, replacing: replacing) }
            }
        }
    }

    /// Cards still showing the server's placeholder load the marker's picture again. With
    /// `replacing` (the marker got a new start) every card showing it does.
    static func postScreenshotReady(_ marker: SceneMarker, replacing: MarkerPictureOrigin? = nil) {
        var userInfo: [String: Any] = ["markerId": marker.id]
        if let replacing { userInfo["replacing"] = replacing }
        NotificationCenter.default.post(
            name: NSNotification.Name("MarkerScreenshotReady"),
            object: nil,
            userInfo: userInfo
        )
    }

    /// End time for a quick pick, written in the same form the field accepts.
    private func quickEndString(_ duration: Int) -> String {
        MarkerTrimModel.timeText(seconds + Double(duration))
    }

    private func parseTime(_ timeString: String) -> Double? {
        if timeString.isEmpty { return nil }
        
        // Many keyboards and languages write the decimals with a comma.
        let typed = timeString.replacingOccurrences(of: ",", with: ".").filter { !$0.isWhitespace }

        // Try direct double first
        if let s = Double(typed) { return s }
        
        // Try MM:SS or HH:MM:SS
        let components = typed.split(separator: ":").compactMap { Double($0) }.reversed()
        var total: Double = 0
        var multiplier: Double = 1
        
        for component in components {
            total += component * multiplier
            multiplier *= 60
        }
        
        return total > 0 ? total : nil
    }
    }


// MARK: - Alert + Sheet Modifier (splits body chain to help type-checker)

private struct SceneDetailAlertModifier: ViewModifier {
    @Binding var showDeleteConfirmation: Bool
    @Binding var showingAddMarkerSheet: Bool
    @Binding var showingGenerateSheet:  Bool
    @Binding var rescanError:           String?
    let title:              String
    let capturedMarkerTime: Double
    let sceneId:            String
    let sceneTagIds:        Set<String>
    let videoSource:        MarkerVideoSource
    let aetherEngine:       AetherSceneEngine?
    let viewModel:          StashDBViewModel
    let onRefresh:          () -> Void
    let onDelete:           () -> Void

    func body(content: Content) -> some View {
        content
            .alert(tr("confirm_really_delete_scene_and_files"), isPresented: $showDeleteConfirmation) {
                Button(tr("action_cancel"), role: .cancel) { }
                Button(tr("action_delete"), role: .destructive) { onDelete() }
            } message: {
                Text(tr("hint_scene_arg_and_all_associated", title))
            }
            .alert(tr("rescan"), isPresented: Binding(get: { rescanError != nil }, set: { if !$0 { rescanError = nil } })) {
                Button(tr("ok"), role: .cancel) { }
            } message: {
                Text(rescanError ?? "")
            }
            .background {
                // On its own view: two sheets on one do not present reliably.
                Color.clear.sheet(isPresented: $showingGenerateSheet) {
                    NavigationStack {
                        ServerTaskOptionsView(kind: .generate, viewModel: viewModel, scene: (id: sceneId, title: title))
                    }
                    .presentationDetents([.large])
                }
            }
            .sheet(isPresented: $showingAddMarkerSheet) {
                AddMarkerSheet(
                    sceneId: sceneId,
                    sceneTitle: title,
                    sceneTagIds: sceneTagIds,
                    seconds: capturedMarkerTime,
                    videoSource: videoSource,
                    aetherEngine: aetherEngine,
                    viewModel: viewModel
                ) { _ in
                    onRefresh()
                }
            }
    }
}

// MARK: - Lifecycle Modifier

private struct SceneDetailLifecycleModifier: ViewModifier {
    let sceneId:           String
    @Binding var isMuted:  Bool
    let aetherEngine:      AetherSceneEngine?
    let onAppear:          () -> Void
    let onDisappear:       () -> Void
    let onPeriodicSync:    () -> Void
    let onRefreshMarkers:  () -> Void
    let onInitialSync:     () -> Void
    let onEnsureAetherAnalysis: () -> Void
    let onPauseForFeeds:   () -> Void
    let handyManager:      HandyManager
    let buttplugManager:   ButtplugManager
    let loveSpouseManager: LoveSpouseManager

    func body(content: Content) -> some View {
        content
            .onAppear { onAppear() }
            .onDisappear { onDisappear() }
            .unmutesOnHardwareVolume($isMuted)
            .onChange(of: isMuted) { _, v in
                aetherEngine?.isMuted = v
            }
            // Feeds taking over the screen stops this player; otherwise its audio kept running
            // underneath the feed until the user swiped.
            .onReceive(NotificationCenter.default.publisher(for: .stashyPauseBackgroundPlayers)) { _ in
                onPauseForFeeds()
            }
            .onReceive(Timer.publish(every: 10, on: .main, in: .common).autoconnect()) { _ in onPeriodicSync() }
            .onChange(of: StashSyncManager.shared.isActive) { _, active in if active { onInitialSync() } }
            .overlay(aetherOverlay)
    }

    /// Only the device-mode toggles: the engine reports play/pause through `onPlayingChanged`
    /// and item swaps through `onAnalysisItemChanged`.
    @ViewBuilder
    private var aetherOverlay: some View {
        if aetherEngine != nil {
            Color.clear
                .onChange(of: handyManager.isStashSyncMode) { _, on in
                    if on { onEnsureAetherAnalysis(); onInitialSync() }
                }
                .onChange(of: buttplugManager.isStashSyncMode) { _, on in
                    if on { onEnsureAetherAnalysis(); onInitialSync() }
                }
                .onChange(of: loveSpouseManager.isStashSyncMode) { _, on in
                    if on { onEnsureAetherAnalysis(); onInitialSync() }
                }
        }
    }
}

/// Reference holder: a `@State` write after disappear would be lost, the work item is not.
private final class PendingStartBox {
    var item: DispatchWorkItem?
}

#endif
