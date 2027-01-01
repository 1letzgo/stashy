#if !os(tvOS)
//
//  ReelsView.swift
//  stashy
//
//  Created by Daniel Goletz on 13.01.26.
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

struct ReelsViewBody: View {
    /// Images' "Keep Rating Visible" also holds for Feeds › Clips (the same media).
    @AppStorage(ImageBackdropMode.clipsKeepRatingKey) var keepsClipRatingVisible = false
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @ObservedObject var tabManager = TabManager.shared
    @ObservedObject var configManager = ServerConfigManager.shared
    @ObservedObject var viewModel: StashDBViewModel
    /// Captured at remount time from ``NavigationCoordinator/reelsDeepLink``.
    let deepLink: ReelsDeepLink
    @EnvironmentObject var coordinator: NavigationCoordinator
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    init(viewModel: StashDBViewModel, deepLink: ReelsDeepLink = .empty) {
        self.viewModel = viewModel
        self.deepLink = deepLink
    }

    @State var didConsumeDeepLink = false
    /// Deep-link already applied `applyFeed` for the new mode; `onChange(reelsMode)` must
    /// not restore the previous Clips session (live chips / default o-counter filter).
    @State var skipNextReelsModeSessionRestore = false
    @State var selectedSortOption: StashDBViewModel.SceneSortOption = StashDBViewModel.SceneSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .scenes) ?? "") ?? .random
    @State var selectedFilter: StashDBViewModel.SavedFilter?
    @State var selectedMarkerFilter: StashDBViewModel.SavedFilter?
    @State var selectedPerformer: ScenePerformer?
    @State var selectedTags: [Tag] = []
    @State var selectedStudio: SceneStudio?
    // Same source as every other embed.
    @State var isMuted = ScenePlayerMute.initialValue()
    @State var currentVisibleSceneId: String?
    @State var showDeleteConfirmation = false
    /// Settings › Design › Editing (formerly a Feeds switch of its own).
    @DeleteActionsShown var showsDeleteActions
    /// For scenes: their Delete removes the file too.
    @DeleteActionsShown(deletesFiles: true) var showsSceneDeleteActions
    /// Item behind the optional overlay delete button (scene / preview with files, or clip image).
    @State var reelsItemToDelete: ReelItemData?
    @State var reelsMode: ReelsMode = Self.sessionRestoredReelsMode()
    @State var selectedMarkerSortOption: StashDBViewModel.SceneMarkerSortOption = StashDBViewModel.SceneMarkerSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .markers) ?? "") ?? .random
    @StateObject var reelsClipImageFilters = DetailLinkedImagesFilterModel(
        scope: .reelsClips,
        initialSort: StashDBViewModel.ImageSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .clips) ?? "") ?? .random
    )
    /// Same catalog scope as Images 1/row — shared with embedded `ImagesView`.
    @StateObject var reelsPicsFilters = DetailLinkedImagesFilterModel(
        scope: .catalogRoot,
        initialSort: StashDBViewModel.ImageSortOption(rawValue: TabManager.shared.getReelsDefaultSort(for: .pics) ?? "") ?? .dateDesc
    )
    @StateObject var reelsPicsViewModel = StashDBViewModel()
    @State var tagEditorTarget: AITagTarget?
    /// Play state to hand back when the tag editor closes.
    @State private var wasPlayingBeforeTagEditor = false
    /// Item the "+" behind the performer names opens the add-performer picker for.
    @State var performerPickerItem: ReelItemData?
    @State private var wasPlayingBeforePerformerPicker = false
    @State var selectedPreviewFilter: StashDBViewModel.SavedFilter?
    @State var showReelsSceneFilterSheet = false
    /// While the scene-style filter sheet hydrates UI (migration / saved-filter list), ignore preset `onChange` so we do not refetch the Reels timeline.
    @State var reelsSceneFilterSheetHydrating = false
    /// Same idea for the clips image filter sheet (`catalogPresetRowSelection` updates).
    @State var reelsClipFilterSheetHydrating = false
    @State var reelsSceneLiveSheetPresetSelection = ""
    @State var reelsMarkerLiveSheetPresetSelection = ""
    @State var reelsPreviewLiveSheetPresetSelection = ""
    @State var reelsSceneLiveChips = SceneLiveChipRowState()
    @State var reelsMarkerLiveChips = SceneLiveChipRowState()
    @State var reelsPreviewLiveChips = SceneLiveChipRowState()
    @State var reelsSceneLivePresets: [SceneLiveFilterPreset] = SceneLiveFilterPresetStore.loadPresets()
    @State var reelsScenePresetNameInput = ""
    @State var showReelsSceneSaveAsAlert = false
    @StateObject var reelsCriteriaDocument = FilterCriteriaDocument(mode: .scenes, pinsDefaults: true)
    /// stashy+ Verticals: the Scenes feed (`reelsMode == .scenes`) with its own criteria, preset to
    /// portrait. The shared scene document swaps between the two variants; this holds the other one.
    @State var reelsVerticals = false
    @State var reelsParkedSceneCriteria: [String: Any] = [:]
    @State var reelsParkedVerticalCriteria: [String: Any] = [:]
    @State var reelsParkedSceneFilter: StashDBViewModel.SavedFilter?
    @State var reelsParkedVerticalFilter: StashDBViewModel.SavedFilter?
    /// Verticals' first visit starts from its own default filter (Settings › Feeds).
    @State var reelsVerticalsVisited = false
    /// Always sent in Verticals, on top of its filter and criteria.
    static let verticalsCriteria: [String: Any] = ["orientation": ["value": ["PORTRAIT"]]]
    @StateObject var reelsMarkerCriteriaDocument = FilterCriteriaDocument(mode: .sceneMarkers, pinsDefaults: true)
    @State var showReelsSceneRenameAlert = false
    @State var showReelsSceneDeleteAlert = false
    @State var isMenuOpen = false
    @State private var menuAutoCloseGeneration = 0
    @State var isMediaZoomed = false
    @State var isRotating = false
    /// Width the feed last laid out at; see `handleFeedResize`.
    @State var feedSizeBox = LiveSizeBox()
    @State var isUIVisible = true
    /// Section chrome faded out once the user swipes through the feed (on top of `isUIVisible`,
    /// which stays the tap toggle). Stays hidden while watching until a tap; flips only at
    /// gesture start / reveal, never per frame.
    @State var isChromeScrollHidden = false
    @State var isUserScrollingReels = false
    /// Snapshot of autoplay when a scroll gesture leaves `.idle` (restore after settle, don't force-play if user had paused).
    @State var reelsWasPlayingBeforeScrollGesture = true
    @State var currentItemIsPlaying = true
    @State var currentItemShowRatingOverlay = false
    @State var showStashSyncSheet = false
    /// Feeds › Scenes "Add Marker": the scene and the time the button was pressed at.
    @State var feedsMarkerDraft: FeedsMarkerDraft?
    /// Feeds played when the marker sheet opened and goes on once it closes.
    @State var resumesAfterMarkerSheet = false
    /// Bumped by a marker created here, so the dots on the time bar follow.
    @State var feedsMarkerRevision = 0
    /// Bewusst `@State`, **nicht** `@StateObject`: Der Scrubber tickt mit 10 Hz und soll
    /// `ReelsViewBody` nicht neu rendern. Observiert wird nur in ``IsolatedScrubberBar``.
    @State var scrubberState = ScrubberState()
    /// Where the time bar sits in the tab bar slot (full above it, or inline beside it).
    @ObservedObject private var timeBarAccessory = FeedsScrubberAccessory.shared
    @State var isInitialized = false
    /// Came back to the foreground under the passcode screen: resume once it is unlocked.
    @State private var resumesAfterUnlock = false
    /// macOS, "Keep playing in background": the feed was playing when its window left the screen
    /// (minimized, hidden, Mac asleep / locked) and goes on once the window is back. Only what
    /// this flag paused is resumed, so a feed that kept playing is never resumed a second time.
    @State private var resumesWhenWindowReturns = false
    /// Set once a remount is announced: this instance is about to be replaced and must not
    /// resume or restart playback in the meantime.
    @State var isBeingReplaced = false
    /// Items whose file the server never generated — found out by playback failing on them.
    @State var unplayableItemIds: Set<String> = []
    /// Set when the feed moved on from a dead row by itself. Dropping rows and paging reshuffle
    /// the stack, which runs a programmatic scroll phase; that phase clears the play intent and
    /// only restores what it found *before* — during a skip cascade that is already `false`, so
    /// the surviving row stayed paused. The flag makes the settle resume playback regardless.
    @State var reelsAutoAdvanceArmed = false
    /// Which saved filter each criteria document was last mirrored from (scenes and previews
    /// share one document). A sync loads the document only when the selection moved on.
    @State var reelsCriteriaDocumentSourceIds: [ReelsMode: String] = [:]
    /// Items whose file has already been asked about, so the feed asks once per item.
    @State var mediaProbedItemIds: Set<String> = []
    /// Reentrancy guard: SwiftUI can fire `onAppear` multiple times during tab
    /// remounts before `isInitialized` flips — each pass would re-bootstrap and
    /// reset arrays/players mid-mount (black first cell).
    @State var isBootstrapping = false
    @State var playTrigger = 0  // Incremented when first item should autoplay
    /// Identity of this Feeds instance for `ReelsPlayerRegistry`'s on-screen bookkeeping.
    @State private var feedPresenceID = UUID()
    /// Coalesces `activateFeed` delayed play kicks so mode switches don't stack timers.
    @State var feedActivationGeneration = 0
    /// `reelsListView` is in the hierarchy (not the loading overlay).
    @State var reelsListMounted = false
    /// Data is ready (or will be) — play only after the list has appeared and settled.
    @State var pendingFeedActivation = false
    @State var pendingRestoreId: String? = nil
    @State var shouldScrollToTopAfterCriterionChange: Bool = false
    @State var restorePageBudget: Int = 0

    var isListEmpty: Bool {
        switch reelsMode {
        case .scenes: return viewModel.scenes.isEmpty
        case .markers, .previews:
            // Rows the feed drops — no stream, or no file behind it on the server — must count
            // as empty here too, otherwise the screen stays black with no spinner and no
            // message.
            return currentReelItems.isEmpty
        case .clips: return viewModel.clips.isEmpty
        case .pics: return false
        }
    }

    /// Mode-specific loading — `viewModel.isLoading` is not set by `fetchScenes` and hid the spinner.
    var isFeedLoading: Bool {
        switch reelsMode {
        case .scenes: return viewModel.isLoadingScenes
        case .markers: return viewModel.isLoadingMarkers
        case .clips: return viewModel.isLoadingClips
        case .previews: return viewModel.isLoadingPreviews || viewModel.isLoading
        case .pics: return false
        }
    }

    /// Same gate as Pics (`isLoadingImages && allImages.isEmpty`): spinner only while a fetch is in flight.
    private var showsBlockingFeedLoad: Bool {
        isFeedLoading && isListEmpty
    }

    private var showsFeedConnectionError: Bool {
        isListEmpty && !isFeedLoading && viewModel.errorMessage != nil
    }

    var body: some View {
        premiumContent
    }


    @ViewBuilder
    private var premiumContent: some View {
        premiumContentBase
            .onAppear {
                // Before `handleOnAppear`: its resume path bumps `playTrigger`, and the rows'
                // play must already see this instance on screen.
                ReelsPlayerRegistry.noteFeedAppeared(feedPresenceID)
                handleOnAppear()
            }
            .onChange(of: coordinator.selectedTab) { oldTab, newTab in
                if newTab == .reels {
                    // A remount is already on its way — the fresh instance owns playback.
                    guard !isBeingReplaced else { return }
                    // Prefer pending performer/tag navigation over plain resume.
                    if applyPendingReelsNavigationFromCoordinator() {
                        return
                    }
                    if !isInitialized {
                        handleOnAppear()
                    } else {
                        reelsResumePlaybackAfterReturn()
                    }
                } else if oldTab == .reels {
                    resumesWhenWindowReturns = false
                    reelsStopPlaybackAndAccessories()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                // iOS pauses playback on backgrounding but never tells SwiftUI, so
                // `currentItemIsPlaying` would stay `true` over a paused player. Pausing here
                // keeps the play button and the player in the same state.
                // macOS: this is `NSApplication.willResignActiveNotification`, which fires on every
                // click into another app's window. With "Keep playing in background" the feed
                // plays on; `macWindowPresence` below pauses it once the window leaves the screen.
                #if os(macOS)
                if tabManager.feedsKeepPlayingInBackground { return }
                #endif
                guard coordinator.selectedTab == .reels, reelsMode != .pics else { return }
                reelsPausePlaybackForLocalTeardown()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
                // Same path the tab switch uses — re-arms the audio session, restores the
                // checkpoint and plays on. Back from the background the feed continues where it
                // was, like after a tab switch.
                // macOS with "Keep playing in background": nothing paused on resign-active, so
                // nothing resumes here (it would restart a playing feed from its checkpoint, or
                // play one the user paused); `macWindowPresence` resumes what it paused.
                #if os(macOS)
                if tabManager.feedsKeepPlayingInBackground { return }
                #endif
                guard coordinator.selectedTab == .reels else { return }
                guard isInitialized else { return }
                // Under the passcode screen the feed waits; it plays on once the app is unlocked.
                if SecurityManager.shared.isAppLocked {
                    resumesAfterUnlock = true
                    return
                }
                reelsResumePlaybackAfterReturn()
            }
            #if os(macOS)
            .macWindowPresence(
                onLeave: {
                    guard tabManager.feedsKeepPlayingInBackground else { return }
                    guard coordinator.selectedTab == .reels, reelsMode != .pics, !isBeingReplaced else { return }
                    // Hide then sleep: the second event finds the feed paused and keeps the flag.
                    guard currentItemIsPlaying, !resumesWhenWindowReturns else { return }
                    resumesWhenWindowReturns = true
                    reelsPausePlaybackForLocalTeardown()
                },
                onReturn: {
                    guard resumesWhenWindowReturns else { return }
                    resumesWhenWindowReturns = false
                    guard coordinator.selectedTab == .reels, isInitialized else { return }
                    // Under the passcode screen the feed waits; it plays on once the app is unlocked.
                    if SecurityManager.shared.isAppLocked {
                        resumesAfterUnlock = true
                        return
                    }
                    reelsResumePlaybackAfterReturn()
                })
            #endif
            .onReceive(SecurityManager.shared.$isAppLocked.dropFirst().removeDuplicates()) { locked in
                guard !locked, resumesAfterUnlock else { return }
                resumesAfterUnlock = false
                guard coordinator.selectedTab == .reels, isInitialized else { return }
                reelsResumePlaybackAfterReturn()
            }
            .onChange(of: coordinator.reelsNavigationToken) { _, _ in
                // Ignore token updates while Feeds is not visible — otherwise an
                // off-tab / soon-remounted instance clears `reelsPerformer` too early.
                guard coordinator.selectedTab == .reels, !isBeingReplaced else { return }
                applyPendingReelsNavigationFromCoordinator()
            }
            .sceneLiveUpdates(using: viewModel)
            .onChange(of: isMenuOpen) { _, newValue in
                guard newValue else { return }
                menuAutoCloseGeneration &+= 1
                let generation = menuAutoCloseGeneration
                DispatchQueue.main.asyncAfter(deadline: .now() + 5.0) {
                    // A later open owns its own close.
                    guard generation == self.menuAutoCloseGeneration else { return }
                    // Clear both flags — leaving rating overlay true would re-lock menus.
                    self.isMenuOpen = false
                    self.currentItemShowRatingOverlay = false
                }
            }
            .onDisappear {
                // A push on Feeds' own stack covers this instance; a tab switch or a remount
                // does not (the tab switch suspends, the remount's new instance is visible).
                ReelsPlayerRegistry.noteFeedDisappeared(
                    feedPresenceID,
                    covered: coordinator.selectedTab == .reels && !isBeingReplaced)
                // Still on Feeds (push/pop or tab remount): pause only — never `suspendPlayback()`.
                // Remount destroys this view *after* the new instance's `onAppear`; suspending here
                // would leave `playIfAllowed` as a permanent no-op for Clips.
                if coordinator.selectedTab == .reels {
                    reelsPausePlaybackForLocalTeardown()
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .reelsWillRemount)) { _ in
                // This instance is on its way out; nothing it does from here may start audio.
                // Opening a channel switches to the Feeds tab in the same pass, and the tab
                // change made this dying instance resume its old item — heard under the new
                // feed until the first swipe tore it down.
                isBeingReplaced = true
                // Tab-bar icon: restart feed from the top (mode/filter stay; position does not).
                markRestartFeedFromTop()
                persistSessionReelsMode()
                saveSessionState(for: reelsMode)
                clearSavedPosition(for: reelsMode)
                ReelsSessionRAM.setString(nil, forKey: reelsPlaybackCheckpointKey(for: reelsMode))
                currentItemIsPlaying = false
                ReelsPlayerRegistry.pauseAll()
                NotificationCenter.default.post(name: .reelsTeardownAllPlayers, object: nil)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("DefaultFilterChanged"))) { notification in
                handleDefaultFilterChanged(notification)
            }
            // Rows ahead of the playhead are checked for files the server never generated —
            // on every new page and every time the feed moves on.
            .onChange(of: viewModel.sceneMarkers.count) { _, _ in
                probeUpcomingMedia()
            }
            .onChange(of: viewModel.previews.count) { _, _ in
                probeUpcomingMedia()
            }
            .onChange(of: currentVisibleSceneId) { _, _ in
                probeUpcomingMedia()
            }
            .onChange(of: viewModel.savedFilters) { _, newValue in
                handleSavedFiltersChanged(newValue)
                if reelsMode == .clips {
                    reelsSyncClipCatalogPresetPickerSelection()
                }
            }
    }

    private var premiumContentBase: some View {
        let withClipAlerts = applyPremiumClipAlerts(premiumContentWithSheets)
        let withSceneAlerts = applyPremiumSceneAlerts(withClipAlerts)
        let withModeLifecycle = applyPremiumModeLifecycle(withSceneAlerts)
        return applyPremiumListLifecycle(withModeLifecycle)
    }

    private var premiumContentWithSheets: some View {
        premiumContentLayout
            // `.automatic` (statt `.visible`), damit gepushte Children ihre eigene
            // Tab-Bar-Sichtbarkeit (z. B. `FullScreenImageView`) durchsetzen können.
            .toolbar(isUIVisible ? .automatic : .hidden, for: .tabBar)
            .sheet(isPresented: $showStashSyncSheet) {
                #if !os(tvOS)
                StashSyncSheet()
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
                #endif
            }
            .sheet(isPresented: $showReelsSceneFilterSheet) {
                reelsSceneStyleFilterSheet
            }
            .onReceive(NotificationCenter.default.publisher(for: .sceneMarkerUpdated)) { _ in feedsMarkerRevision += 1 }
            .sheet(item: $feedsMarkerDraft, onDismiss: {
                if resumesAfterMarkerSheet { currentItemIsPlaying = true }
                resumesAfterMarkerSheet = false
            }) { draft in
                // No engine handed over: the row owns it. The marker gets its still from the server.
                AddMarkerSheet(
                    sceneId: draft.scene.id,
                    sceneTitle: draft.scene.displayTitle ?? tr("unknown_title"),
                    sceneTagIds: Set((draft.scene.tags ?? []).map(\.id)),
                    seconds: draft.seconds,
                    videoSource: MarkerVideoSource(scene: draft.scene),
                    aetherEngine: nil,
                    viewModel: viewModel
                ) { start in
                    FeedsMarkerTimes.add(start, for: draft.scene.id)
                    feedsMarkerRevision += 1
                }
            }
            .sheet(isPresented: $reelsClipImageFilters.showFilterSortSheet) {
                reelsClipFilterSortSheet
            }
            .sheet(item: $tagEditorTarget) { target in
                // Lists patch themselves through the *TagsUpdated broadcasts.
                AddTagsSheet(target: target, viewModel: viewModel) { _ in }
            }
            .onChange(of: tagEditorTarget?.id) { _, newValue in
                // Nobody wants a clip looping with sound behind the tag picker.
                if newValue != nil {
                    wasPlayingBeforeTagEditor = currentItemIsPlaying
                    currentItemIsPlaying = false
                    ReelsPlayerRegistry.pauseAll()
                    NotificationCenter.default.post(name: .reelsPauseAllPlayers, object: nil)
                } else if wasPlayingBeforeTagEditor {
                    wasPlayingBeforeTagEditor = false
                    currentItemIsPlaying = true
                    ReelsPlayerRegistry.resumePlayback()
                    playTrigger += 1
                }
            }
            .sheet(item: $performerPickerItem) { item in
                AddPerformerToSceneSheet(
                    sceneId: item.sceneID ?? "",
                    currentPerformers: knownPerformers(of: item) ?? [],
                    viewModel: viewModel,
                    savePerformerIds: clipPerformerSaver(for: item)
                ) { updated in
                    applyEditedPerformers(updated, to: item)
                }
            }
            .onChange(of: performerPickerItem?.id) { _, newValue in
                // Same pause/resume as the tag picker.
                if newValue != nil {
                    wasPlayingBeforePerformerPicker = currentItemIsPlaying
                    currentItemIsPlaying = false
                    ReelsPlayerRegistry.pauseAll()
                    NotificationCenter.default.post(name: .reelsPauseAllPlayers, object: nil)
                } else if wasPlayingBeforePerformerPicker {
                    wasPlayingBeforePerformerPicker = false
                    currentItemIsPlaying = true
                    ReelsPlayerRegistry.resumePlayback()
                    playTrigger += 1
                }
            }
    }

    @ViewBuilder
    private var premiumContentLayout: some View {
        ZStack {
            StashyThemeFill(role: .app)
                .ignoresSafeArea()

            if reelsMode == .pics {
                if isInitialized {
                    ImagesView(
                        catalogBrowserViewModel: reelsPicsViewModel,
                        forceOneColumnFeed: true,
                        feedsEmbedded: true,
                        sharedImageListFilters: reelsPicsFilters
                    )
                    // A name filters the feed by that performer, like Clips.
                    .environment(\.imageFeedPerformerTap) { performer in
                        applyPerformerFilter(performer.toScenePerformer())
                    }
                } else {
                    StandardLoadingView(message: tr("loading_feeds"))
                }
            } else if showsBlockingFeedLoad {
                loadingStateView
            } else if showsFeedConnectionError {
                errorStateView
            } else if isListEmpty {
                emptyStateView
            } else {
                reelsListView()
                    .ignoresSafeArea(reelsPremiumContentSafeAreaRegions)
            }
        }
        .navigationBarHidden(true)
        .safeAreaInset(edge: .top, spacing: 0) {
            if !StashyChromePlacement.prefersBottom {
                reelsNavBar(currentItem: currentVisibleReelItem)
                    .allowsHitTesting(isUIVisible && !isChromeScrollHidden)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let currentItem = currentVisibleReelItem
            VStack(spacing: 0) {
                if StashyChromePlacement.prefersBottom {
                    reelsNavBar(currentItem: currentItem)
                        .allowsHitTesting(isUIVisible && !isChromeScrollHidden)
                }
                if !reelsBottomChromeSuppressed {
                    reelsInfoOverlay(currentItem: currentItem)
                        // The full time bar in the tab bar slot sits right under the tag row; give
                        // it the 8 pt the in-feed bar had. Inline beside the shrunk tab bar the
                        // gap is already there.
                        .padding(.bottom, timeBarAccessory.showsBar && !timeBarAccessory.isInline ? 8 : 0)
                    reelsScrubberBar(currentItem: currentItem)
                }
            }
            // Scrubber / info overlay must stay interactive whenever the chrome is visible.
            .allowsHitTesting(isUIVisible || (keepsClipRatingVisible && reelsMode == .clips))
        }
    }

    @ViewBuilder
    private var loadingStateView: some View {
        StandardLoadingView(message: tr("loading_feeds"))
    }

    @ViewBuilder
    private var emptyStateView: some View {
        SharedEmptyStateView(
            icon: emptyStateIcon,
            title: emptyStateTitle,
            buttonText: tr("action_reload"),
            onRetry: retryCurrentFeedFetch
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyStateIcon: String {
        switch reelsMode {
        case .scenes: return "film"
        case .markers: return "bookmark.fill"
        case .clips: return "photo.on.rectangle.angled"
        case .previews: return "play.rectangle"
        case .pics: return "camera.fill"
        }
    }

    private var emptyStateTitle: String {
        switch reelsMode {
        case .scenes: return tr("empty_scenes_found")
        case .markers: return tr("empty_markers_found")
        case .clips: return tr("empty_clips_found")
        case .previews: return tr("empty_previews_found")
        case .pics: return tr("empty_images_found")
        }
    }

    @ViewBuilder
    private var errorStateView: some View {
        ConnectionErrorView(title: viewModel.errorMessage ?? tr("server_not_reachable"), onRetry: retryCurrentFeedFetch)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Feeds-Tab: optionales externes ViewModel (z. B. von ``MainTabView``), damit Listen beim Tab-Wechsel warm bleiben; Session-Position weiter in ``ReelsSessionRAM``.
struct ReelsView: View {
    @StateObject private var ownedViewModel = StashDBViewModel()
    private let externalViewModel: StashDBViewModel?
    let deepLink: ReelsDeepLink

    init(viewModel: StashDBViewModel? = nil, deepLink: ReelsDeepLink = .empty) {
        self.externalViewModel = viewModel
        self.deepLink = deepLink
    }

    var body: some View {
        ReelsViewBody(viewModel: externalViewModel ?? ownedViewModel, deepLink: deepLink)
    }
}

#endif
